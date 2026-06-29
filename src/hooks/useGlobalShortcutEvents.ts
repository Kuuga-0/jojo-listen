import { useEffect, useRef } from 'react';
import { listen, type UnlistenFn } from '@tauri-apps/api/event';
import type { ShortcutCallbacks } from './useKeyboardShortcuts';

/**
 * Map from Rust-side action ids (see `src-tauri/src/shortcuts.rs`) to the
 * corresponding `ShortcutCallbacks` key. Kept here so the frontend has a
 * single source of truth for the global-shortcut dispatch table.
 */
const ACTION_TO_CALLBACK: Record<string, keyof ShortcutCallbacks | 'togglePopover'> = {
  play_pause: 'onPlayPause',
  seek_backward: 'onSeekBackward',
  seek_forward: 'onSeekForward',
  prev_subtitle: 'onPreviousSubtitle',
  next_subtitle: 'onNextSubtitle',
  set_a_point: 'onSetAPoint',
  set_b_point: 'onSetBPoint',
  toggle_ab_loop: 'onToggleABLoop',
  clear_ab_loop: 'onClearABLoop',
  decrease_speed: 'onDecreaseSpeed',
  increase_speed: 'onIncreaseSpeed',
  cycle_mode: 'onToggleStealth',
  toggle_click_through: 'onToggleClickThrough',
  panic_hide: 'onPanicHide',
  toggle_audio_only: 'onToggleAudioOnly',
  open_settings: 'onOpenSettings',
  escape: 'onEscape',
  // NB: `toggle_popover` is intentionally NOT mapped here. The Rust side owns
  // the OS-window toggle (lib.rs `app.listen("shortcut://toggle_popover")` →
  // `tray::toggle_popover`) so ⌃⌘J works even before the renderer subscribes.
  // The frontend only *reflects* the resulting `popover://visibility-changed`
  // event into React state (see App.tsx). Mapping it here too made one ⌃⌘J
  // press toggle the window twice, leaving it stuck hidden.
};

export interface UseGlobalShortcutEventsOptions {
  callbacks: ShortcutCallbacks;
  onTogglePopover: () => void;
}

/**
 * Subscribe to the `shortcut://<action_id>` events emitted by the Rust-side
 * global shortcut layer. Each event maps to the same callback the DOM-level
 * `useKeyboardShortcuts` hook uses, so the two layers stay in lockstep.
 *
 * Uses a stable callbacks ref so the listen subscription only re-binds when
 * the component remounts; callback identity changes do not re-subscribe.
 */
export function useGlobalShortcutEvents({
  callbacks,
  onTogglePopover,
}: UseGlobalShortcutEventsOptions): void {
  const callbacksRef = useRef(callbacks);
  callbacksRef.current = callbacks;
  const togglePopoverRef = useRef(onTogglePopover);
  togglePopoverRef.current = onTogglePopover;

  useEffect(() => {
    const unlisteners: UnlistenFn[] = [];
    let cancelled = false;

    const subscribe = async () => {
      for (const [actionId, cbKey] of Object.entries(ACTION_TO_CALLBACK)) {
        const eventName = `shortcut://${actionId}`;
        const unlisten = await listen(eventName, () => {
          if (cbKey === 'togglePopover') {
            togglePopoverRef.current();
            return;
          }
          const fn = callbacksRef.current[cbKey];
          if (typeof fn === 'function') {
            fn();
          }
        });
        if (cancelled) {
          unlisten();
        } else {
          unlisteners.push(unlisten);
        }
      }
    };

    subscribe().catch((err) => {
      console.error('[useGlobalShortcutEvents] failed to subscribe:', err);
    });

    return () => {
      cancelled = true;
      for (const fn of unlisteners) {
        fn();
      }
    };
  }, []);
}
