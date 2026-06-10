import { useEffect, type ReactNode } from 'react';
import { getCurrentWindow } from '@tauri-apps/api/window';

export interface SubtitleBarProps {
  /** The rendered subtitle line. When null/undefined, the empty-state copy renders. */
  subtitleContent?: ReactNode;
  /** When true, the bar is unclickable and the border swaps to the accent tint. */
  isClickThrough: boolean;
}

/**
 * SubtitleBar is the 800x100 subtitle-only overlay surface.
 * The entire surface is a Tauri drag region except the subtitle text wrapper,
 * which opts out so word clicks still reach SubtitleRenderer.
 *
 * Click-through is delegated to the Tauri window via setIgnoreCursorEvents so
 * the OS-level cursor truly passes through, not just CSS pointer-events.
 */
export function SubtitleBar({ subtitleContent, isClickThrough }: SubtitleBarProps) {
  useEffect(() => {
    const win = getCurrentWindow();
    win.setIgnoreCursorEvents(isClickThrough).catch((err) => {
      console.error('[SubtitleBar] setIgnoreCursorEvents failed:', err);
    });
    return () => {
      // Always restore cursor events on unmount so the next surface is clickable.
      win.setIgnoreCursorEvents(false).catch(() => {});
    };
  }, [isClickThrough]);

  const borderColor = isClickThrough
    ? 'rgba(108, 99, 255, 0.3)'
    : 'var(--border)';

  return (
    <div
      data-tauri-drag-region
      data-testid="subtitle-bar"
      style={{
        ...styles.container,
        borderColor,
      }}
    >
      <div
        data-tauri-drag-region="false"
        data-testid="subtitle-bar-content"
        style={styles.content}
      >
        {subtitleContent ?? (
          <span style={styles.placeholder}>No subtitle</span>
        )}
      </div>
    </div>
  );
}

const styles: Record<string, React.CSSProperties> = {
  container: {
    width: '100%',
    height: '100%',
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'center',
    boxSizing: 'border-box',
    borderRadius: 'var(--radius-md)',
    border: '1px solid var(--border)',
    backgroundColor: 'var(--bg-secondary)',
    backdropFilter: 'var(--blur-lg)',
    WebkitBackdropFilter: 'var(--blur-lg)',
    transition: 'border-color 200ms ease',
    overflow: 'hidden',
  },
  content: {
    flex: 1,
    textAlign: 'center',
    padding: '0 var(--space-4)',
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-xl)',
    lineHeight: 1.3,
    fontWeight: 500,
  },
  placeholder: {
    color: 'var(--text-muted)',
    fontSize: 'var(--font-size-sm)',
    fontStyle: 'italic',
  },
};
