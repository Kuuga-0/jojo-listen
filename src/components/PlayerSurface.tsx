import type { ReactNode } from 'react';
import { SubtitleBar } from './SubtitleBar';

export type PlayerSurfaceKind = 'mini' | 'subtitle-bar';

export interface PlayerSurfaceProps {
  /** Which player surface to render. */
  surface: PlayerSurfaceKind;
  /** Mini-mode video child (typically <VideoPlayer />). */
  children: ReactNode;
  /** Optional subtitle line; appears as a bottom overlay in mini, full surface in subtitle-bar. */
  subtitleContent?: ReactNode;
  /** Click-through state — only meaningful in subtitle-bar mode. */
  isClickThrough: boolean;
}

/**
 * PlayerSurface renders the borderless player chrome in either mini or
 * subtitle-bar shape. Window-level setSize / setDecorations / setAlwaysOnTop
 * are owned by App.tsx so this component is a pure presentational surface.
 *
 * Native Tauri `data-tauri-drag-region` is used for window dragging instead
 * of a hand-rolled mousedown loop; the old StealthMode drag handler had a
 * stale-closure bug on `isDragging` that this design removes by construction.
 */
export function PlayerSurface({
  surface,
  children,
  subtitleContent,
  isClickThrough,
}: PlayerSurfaceProps) {
  if (surface === 'subtitle-bar') {
    return (
      <div style={styles.root} data-testid="player-surface" data-surface={surface}>
        {/*
          Keep the video child mounted but hidden offscreen so audio + cue
          tracking keep advancing while the user is in subtitle-only mode.
          Unmounting it would lose playback state on every mode swap.
        */}
        <div style={styles.hiddenVideoMount} aria-hidden="true">
          {children}
        </div>
        <SubtitleBar
          subtitleContent={subtitleContent}
          isClickThrough={isClickThrough}
        />
      </div>
    );
  }

  return (
    <div style={styles.root} data-testid="player-surface" data-surface={surface}>
      <div
        data-tauri-drag-region
        data-testid="drag-region"
        style={styles.dragRegion}
      />
      <div style={styles.miniContainer}>
        <div style={styles.miniVideo}>{children}</div>
        {subtitleContent && (
          <div style={styles.miniSubtitleOverlay}>{subtitleContent}</div>
        )}
      </div>
    </div>
  );
}

const styles: Record<string, React.CSSProperties> = {
  root: {
    position: 'relative',
    width: '100%',
    height: '100%',
    overflow: 'hidden',
    borderRadius: 'var(--radius-md)',
    backgroundColor: 'var(--bg-primary)',
  },
  dragRegion: {
    position: 'absolute',
    top: 0,
    left: 0,
    right: 0,
    height: 'var(--chrome-drag-region-height)',
    zIndex: 100,
  },
  miniContainer: {
    position: 'relative',
    width: '100%',
    height: '100%',
  },
  miniVideo: {
    position: 'absolute',
    inset: 0,
    backgroundColor: 'var(--bg-primary)',
  },
  hiddenVideoMount: {
    position: 'absolute',
    width: 0,
    height: 0,
    overflow: 'hidden',
    opacity: 0,
    pointerEvents: 'none',
  },
  miniSubtitleOverlay: {
    position: 'absolute',
    left: 0,
    right: 0,
    bottom: 0,
    padding: 'var(--space-3) var(--space-4)',
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-md)',
    background:
      'linear-gradient(to top, rgba(0, 0, 0, 0.6), rgba(0, 0, 0, 0))',
    pointerEvents: 'auto',
    zIndex: 50,
  },
};
