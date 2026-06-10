//! Anchor the popover window under the macOS menubar / above the Windows tray.
//!
//! Phase 9 scope: compute and apply a sensible position relative to the
//! primary monitor. Tray-icon screen-position queries are not exposed by
//! Tauri 2's `TrayIconEvent::Click` payload in all platforms yet, so the
//! current implementation centers horizontally on the primary monitor and
//! drops the popover under the menubar (mac) / above the taskbar (win).
//!
//! TODO refinements deferred to a follow-up:
//! - Read the real tray icon X via the `position` field on click events when
//!   Tauri 2 stabilises it across platforms.
//! - macOS: query the live menubar thickness via `NSStatusBar` instead of
//!   the 24px constant. Notched MacBook Pros ship a ~38px menubar.
//! - Windows: query the actual taskbar rect via `SHAppBarMessage`
//!   (`ABM_GETTASKBARPOS`) so docked-side and auto-hide taskbars are handled.

use tauri::{LogicalPosition, Runtime, WebviewWindow};

#[cfg(target_os = "macos")]
const MACOS_MENUBAR_HEIGHT: f64 = 24.0;
#[cfg(target_os = "macos")]
const MACOS_POPOVER_GAP: f64 = 4.0;

#[cfg(not(target_os = "macos"))]
const WINDOWS_TASKBAR_HEIGHT: f64 = 40.0;
#[cfg(not(target_os = "macos"))]
const WINDOWS_POPOVER_GAP: f64 = 8.0;

const POPOVER_WIDTH: f64 = 360.0;
const POPOVER_HEIGHT: f64 = 480.0;

/// Compute and apply the popover anchor position for the current platform.
///
/// On macOS the popover lands centered horizontally on the primary monitor,
/// just below the menubar. On Windows it lands centered horizontally just
/// above the taskbar.
pub fn anchor_popover_under_tray<R: Runtime>(window: &WebviewWindow<R>) -> tauri::Result<()> {
    let monitor = match window.primary_monitor()? {
        Some(m) => m,
        None => {
            log::warn!("anchor_popover_under_tray: no primary monitor reported");
            return Ok(());
        }
    };

    let scale = monitor.scale_factor();
    let size = monitor.size();
    let monitor_pos = monitor.position();

    // Convert physical → logical units so LogicalPosition is correct on HiDPI.
    let monitor_left = monitor_pos.x as f64 / scale;
    let monitor_top = monitor_pos.y as f64 / scale;
    let monitor_width = size.width as f64 / scale;
    #[cfg(not(target_os = "macos"))]
    let monitor_height = size.height as f64 / scale;

    let center_x = monitor_left + (monitor_width - POPOVER_WIDTH) / 2.0;

    #[cfg(target_os = "macos")]
    let y = monitor_top + MACOS_MENUBAR_HEIGHT + MACOS_POPOVER_GAP;

    #[cfg(not(target_os = "macos"))]
    let y = monitor_top + monitor_height - WINDOWS_TASKBAR_HEIGHT - POPOVER_HEIGHT
        - WINDOWS_POPOVER_GAP;

    window.set_position(LogicalPosition::new(center_x, y))?;
    Ok(())
}

/// Show the popover window: anchor → setSize → show → focus.
pub fn show_popover<R: Runtime>(window: &WebviewWindow<R>) -> tauri::Result<()> {
    use tauri::LogicalSize;
    window.set_size(LogicalSize::new(POPOVER_WIDTH, POPOVER_HEIGHT))?;
    anchor_popover_under_tray(window)?;
    window.show()?;
    window.set_focus()?;
    Ok(())
}

/// Hide the popover window.
pub fn hide_popover<R: Runtime>(window: &WebviewWindow<R>) -> tauri::Result<()> {
    window.hide()?;
    Ok(())
}
