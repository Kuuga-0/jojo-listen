import { useCallback, useEffect, useRef, useState, type ReactNode } from 'react';
import { Play, Pause } from '@phosphor-icons/react';
import { useReducedMotion } from 'motion/react';
import { SubtitleBar } from './SubtitleBar';
import type { PlaybackRate } from '../lib/player/video';

export type PlayerSurfaceKind = 'mini' | 'subtitle-bar';

/** How long the mini hover chrome lingers after the pointer goes idle. */
const HOVER_CHROME_LINGER_MS = 2000;

export interface PlayerSurfaceProps {
  /** Which player surface to render. */
  surface: PlayerSurfaceKind;
  /** Mini-mode video child (typically <VideoPlayer />). */
  children: ReactNode;
  /** Optional subtitle line; appears as a bottom overlay in mini, full surface in subtitle-bar. */
  subtitleContent?: ReactNode;
  /** Click-through state, only meaningful in subtitle-bar mode. */
  isClickThrough: boolean;
  /** Mini transport: whether the video is playing (drives the glyph). */
  isPlaying?: boolean;
  /** Mini transport: toggle play/pause. When omitted, the cluster is hidden. */
  onPlayPause?: () => void;
  /** Mini transport: current playback rate label. */
  playbackRate?: PlaybackRate;
  /** Mini transport: cycle playback speed. When omitted, the speed pill is hidden. */
  onCycleSpeed?: () => void;
}

/**
 * PlayerSurface renders the borderless player chrome in either mini or
 * subtitle-bar shape. Window-level setSize / setDecorations / setAlwaysOnTop
 * are owned by App.tsx so this component is a pure presentational surface.
 *
 * Mini is "frameless cinema": the video fills a designed floating pane (radius
 * + rim-light + card shadow), with all chrome hidden until the pointer moves.
 * On hover, a faint hairline reveals along the drag strip and a minimal
 * transport cluster (play/pause + speed) appears bottom-right over a small
 * scrim, then auto-hides ~2s after the pointer goes idle. Calm and invisible
 * by default.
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
  isPlaying = false,
  onPlayPause,
  playbackRate,
  onCycleSpeed,
}: PlayerSurfaceProps) {
  const prefersReducedMotion = useReducedMotion();
  const [chromeVisible, setChromeVisible] = useState(false);
  const hideTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  const revealChrome = useCallback(() => {
    if (hideTimerRef.current) {
      clearTimeout(hideTimerRef.current);
    }
    setChromeVisible(true);
    hideTimerRef.current = setTimeout(() => {
      setChromeVisible(false);
    }, HOVER_CHROME_LINGER_MS);
  }, []);

  const hideChrome = useCallback(() => {
    if (hideTimerRef.current) {
      clearTimeout(hideTimerRef.current);
      hideTimerRef.current = null;
    }
    setChromeVisible(false);
  }, []);

  useEffect(() => {
    return () => {
      if (hideTimerRef.current) {
        clearTimeout(hideTimerRef.current);
      }
    };
  }, []);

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

  const showTransport = Boolean(onPlayPause);
  // Under reduced motion the chrome appears/disappears instantly (no fade).
  const chromeTransition = prefersReducedMotion
    ? 'none'
    : 'opacity var(--motion-base)';

  return (
    <div
      style={styles.miniRoot}
      data-testid="player-surface"
      data-surface={surface}
      onPointerMove={revealChrome}
      onPointerLeave={hideChrome}
    >
      <div
        data-tauri-drag-region
        data-testid="drag-region"
        style={{
          ...styles.dragRegion,
          // A faint hairline reveals along the drag strip on hover so the
          // grab affordance is discoverable without ever boxing the surface.
          borderBottom: chromeVisible
            ? '1px solid var(--border)'
            : '1px solid transparent',
          transition: prefersReducedMotion
            ? 'none'
            : 'border-color var(--motion-base)',
        }}
      />
      <div style={styles.miniContainer}>
        <div style={styles.miniVideo}>{children}</div>
        {subtitleContent && (
          <div style={styles.miniSubtitleOverlay}>{subtitleContent}</div>
        )}
        {showTransport && (
          <div
            data-testid="mini-transport"
            style={{
              ...styles.transportCluster,
              opacity: chromeVisible ? 1 : 0,
              pointerEvents: chromeVisible ? 'auto' : 'none',
              transition: chromeTransition,
            }}
          >
            <button
              type="button"
              style={styles.transportButton}
              onClick={onPlayPause}
              aria-label={isPlaying ? 'Pause' : 'Play'}
              data-testid="mini-play-pause"
            >
              {isPlaying ? (
                <Pause weight="fill" size={16} color="var(--accent)" />
              ) : (
                // Paused glyph stays ink, matching the now-playing strip: on
                // the mini surface the single live Iris is the active subtitle
                // word, so a resting transport must not light a second accent.
                <Play weight="fill" size={16} color="var(--text-primary)" />
              )}
            </button>
            {onCycleSpeed && playbackRate !== undefined && (
              <button
                type="button"
                style={styles.transportSpeed}
                onClick={onCycleSpeed}
                aria-label="Cycle playback speed"
                data-testid="mini-speed"
              >
                {playbackRate}x
              </button>
            )}
          </div>
        )}
      </div>
    </div>
  );
}

const styles: Record<string, React.CSSProperties> = {
  // subtitle-bar root stays a bare positioning frame; the SubtitleBar paints
  // its own glass surface.
  root: {
    position: 'relative',
    width: '100%',
    height: '100%',
    overflow: 'hidden',
    borderRadius: 'var(--radius-md)',
    backgroundColor: 'var(--bg-primary)',
  },
  // Mini root is a designed floating pane: radius + card lift + rim-light.
  miniRoot: {
    position: 'relative',
    width: '100%',
    height: '100%',
    overflow: 'hidden',
    borderRadius: 'var(--radius-md)',
    backgroundColor: 'var(--bg-primary)',
    boxShadow: 'var(--shadow-card-rim)',
  },
  dragRegion: {
    position: 'absolute',
    top: 0,
    left: 0,
    right: 0,
    height: 'var(--chrome-drag-region-height)',
    zIndex: 100,
    boxSizing: 'border-box',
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
  // The overlay is just a positioned slot; the SubtitleRenderer's `overlay`
  // variant supplies its own floating scrim card, so no full-width gradient
  // bar lives here anymore.
  miniSubtitleOverlay: {
    position: 'absolute',
    left: 0,
    right: 0,
    bottom: 0,
    height: '40%',
    pointerEvents: 'none',
    zIndex: 50,
  },
  transportCluster: {
    position: 'absolute',
    right: 'var(--space-3)',
    bottom: 'var(--space-3)',
    display: 'flex',
    alignItems: 'center',
    gap: 'var(--space-1)',
    padding: 'var(--space-1)',
    background: 'var(--overlay)',
    borderRadius: 'var(--radius-sm)',
    zIndex: 60,
  },
  transportButton: {
    width: '28px',
    height: '28px',
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    padding: 0,
    background: 'transparent',
    border: 'none',
    borderRadius: 'var(--radius-xs)',
    color: 'var(--text-primary)',
    cursor: 'pointer',
    transition: 'background-color var(--motion-fast)',
  },
  transportSpeed: {
    height: '28px',
    minWidth: '40px',
    padding: '0 var(--space-2)',
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    background: 'transparent',
    border: 'none',
    borderRadius: 'var(--radius-xs)',
    color: 'var(--text-primary)',
    fontFamily: 'var(--font-mono)',
    fontSize: 'var(--font-size-sm)',
    cursor: 'pointer',
    transition: 'background-color var(--motion-fast)',
  },
};
