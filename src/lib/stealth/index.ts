// Covert / stealth window control.
import { invoke } from '@tauri-apps/api/core';

/**
 * Show or hide the main OS window. Backs the boss-key (panic) and audio-only
 * (ghost) features; content protection itself is always-on and configured in
 * Rust at startup.
 */
export async function setMainWindowVisible(visible: boolean): Promise<void> {
  await invoke('set_main_window_visible', { visible });
}
