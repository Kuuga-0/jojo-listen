import { useCallback } from 'react';
import {
  Play,
  Pause,
  CaretLeft,
  CaretRight,
} from '@phosphor-icons/react';
import { useReducedMotion } from 'motion/react';
import type { ABLoopStatus } from '../hooks/useABLoop';
import type { PlaybackRate } from '../lib/player/video';

export type StripSurface = 'mini' | 'subtitle-bar';

export interface NowPlayingStripProps {
  videoTitle: string;
  currentTime: number;
  duration: number;
  isPlaying: boolean;
  onPlayPause: () => void;
  onPrevSub: () => void;
  onNextSub: () => void;
  abLoopStatus: ABLoopStatus;
  abLoopATime: number | null;
  abLoopBTime: number | null;
  onABLoopAdvance: () => void;
  playbackRate: PlaybackRate;
  onCycleSpeed: () => void;
  surface: StripSurface;
  onSwitchSurface: (target: StripSurface) => void;
}

function formatClock(seconds: number): string {
  if (!isFinite(seconds) || seconds < 0) return '00:00';
  const m = Math.floor(seconds / 60);
  const s = Math.floor(seconds % 60);
  return `${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
}

function formatABLoopLabel(
  status: ABLoopStatus,
  aTime: number | null,
  bTime: number | null,
): string {
  switch (status) {
    case 'idle':
      return 'Set A';
    case 'a_set':
      return `A ${formatClock(aTime ?? 0)} · Set B`;
    case 'ab_set':
      return `Loop A ${formatClock(aTime ?? 0)} → B ${formatClock(bTime ?? 0)}`;
    case 'looping':
      return `Loop A ${formatClock(aTime ?? 0)} → B ${formatClock(bTime ?? 0)}`;
    default:
      return 'Set A';
  }
}

/**
 * NowPlayingStrip renders the playing-state surface inside the popover.
 * Visual contract: 76px tall, 2px accent left line (pulses while looping),
 * three rows: title + timestamp, transport + A-B + speed, mode chips.
 *
 * The accent left line is the ONE place violet appears on this strip
 * (plus the active mode chip border and the play/pause glyph fill).
 */
export function NowPlayingStrip({
  videoTitle,
  currentTime,
  duration,
  isPlaying,
  onPlayPause,
  onPrevSub,
  onNextSub,
  abLoopStatus,
  abLoopATime,
  abLoopBTime,
  onABLoopAdvance,
  playbackRate,
  onCycleSpeed,
  surface,
  onSwitchSurface,
}: NowPlayingStripProps) {
  const prefersReducedMotion = useReducedMotion();

  const handleSwitchMini = useCallback(() => {
    onSwitchSurface('mini');
  }, [onSwitchSurface]);

  const handleSwitchBar = useCallback(() => {
    onSwitchSurface('subtitle-bar');
  }, [onSwitchSurface]);

  // The 1.6s soft pulse lives on the A-B status glyph while looping, the one
  // moving "live" signal on the strip. Suppressed under reduced motion.
  const abPulseAnimation =
    abLoopStatus === 'looping' && !prefersReducedMotion
      ? { animation: 'jojo-ab-loop-pulse 1.6s ease-in-out infinite alternate' }
      : undefined;

  return (
    <div style={styles.strip} data-testid="now-playing-strip">
      <div style={styles.accentLine} />

      <div style={styles.body}>
        <div style={styles.row1}>
          <span style={styles.title} data-testid="now-playing-title">
            {videoTitle}
          </span>
          <span style={styles.titleSeparator}>{'·'}</span>
          <span style={styles.timestamps}>
            {formatClock(currentTime)} / {formatClock(duration)}
          </span>
        </div>

        <div style={styles.row2}>
          <button
            type="button"
            style={styles.iconButton}
            onClick={onPlayPause}
            aria-label={isPlaying ? 'Pause' : 'Play'}
            data-testid="now-playing-play-pause"
          >
            {isPlaying ? (
              <Pause weight="fill" size={16} color="var(--accent)" />
            ) : (
              <Play weight="fill" size={16} color="var(--text-primary)" />
            )}
          </button>
          <button
            type="button"
            style={styles.iconButton}
            onClick={onPrevSub}
            aria-label="Previous subtitle"
            data-testid="now-playing-prev-sub"
          >
            <CaretLeft weight="regular" size={16} />
          </button>
          <button
            type="button"
            style={styles.iconButton}
            onClick={onNextSub}
            aria-label="Next subtitle"
            data-testid="now-playing-next-sub"
          >
            <CaretRight weight="regular" size={16} />
          </button>

          <button
            type="button"
            style={{
              ...styles.pillButton,
              ...(abLoopStatus === 'looping' ? styles.pillButtonLooping : {}),
              ...abPulseAnimation,
            }}
            onClick={onABLoopAdvance}
            aria-label="A-B loop control"
            data-testid="now-playing-ab-pill"
          >
            {formatABLoopLabel(abLoopStatus, abLoopATime, abLoopBTime)}
          </button>

          <button
            type="button"
            style={{ ...styles.pillButton, ...styles.speedPill }}
            onClick={onCycleSpeed}
            aria-label="Cycle playback speed"
            data-testid="now-playing-speed-pill"
          >
            {playbackRate}x
          </button>
        </div>

        <div style={styles.row3}>
          <button
            type="button"
            style={{
              ...styles.modeChip,
              ...(surface === 'mini' ? styles.modeChipActive : {}),
            }}
            onClick={handleSwitchMini}
            data-testid="now-playing-chip-mini"
          >
            Mini
          </button>
          <button
            type="button"
            style={{
              ...styles.modeChip,
              ...(surface === 'subtitle-bar' ? styles.modeChipActive : {}),
            }}
            onClick={handleSwitchBar}
            data-testid="now-playing-chip-bar"
          >
            Subtitle bar
          </button>
        </div>
      </div>
    </div>
  );
}

const styles = {
  strip: {
    position: 'relative',
    display: 'flex',
    height: '76px',
    background: 'var(--bg-secondary)',
    backdropFilter: 'var(--blur-md)',
    WebkitBackdropFilter: 'var(--blur-md)',
    borderBottom: '1px solid var(--border)',
  },
  accentLine: {
    width: '2px',
    background: 'var(--accent)',
    flexShrink: 0,
  },
  body: {
    flex: 1,
    display: 'flex',
    flexDirection: 'column',
    justifyContent: 'space-between',
    padding: 'var(--space-2) var(--space-3)',
    minWidth: 0,
  },
  row1: {
    display: 'flex',
    alignItems: 'center',
    gap: 'var(--space-2)',
    fontSize: 'var(--font-size-sm)',
    color: 'var(--text-primary)',
    minWidth: 0,
  },
  title: {
    fontWeight: 500,
    overflow: 'hidden',
    textOverflow: 'ellipsis',
    whiteSpace: 'nowrap',
    minWidth: 0,
  },
  titleSeparator: {
    color: 'var(--text-muted)',
    flexShrink: 0,
  },
  timestamps: {
    fontFamily: 'var(--font-mono)',
    color: 'var(--text-secondary)',
    flexShrink: 0,
  },
  row2: {
    display: 'flex',
    alignItems: 'center',
    gap: 'var(--space-2)',
  },
  row3: {
    display: 'flex',
    alignItems: 'center',
    gap: 'var(--space-2)',
  },
  iconButton: {
    width: '24px',
    height: '24px',
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    background: 'transparent',
    border: 'none',
    borderRadius: 'var(--radius-xs)',
    color: 'var(--text-primary)',
    cursor: 'pointer',
    padding: 0,
    transition: 'background-color var(--motion-fast)',
  },
  pillButton: {
    height: '22px',
    padding: '0 var(--space-2)',
    background: 'transparent',
    border: '1px solid var(--border)',
    borderRadius: 'var(--radius-pill)',
    color: 'var(--text-secondary)',
    fontSize: 'var(--font-size-xs)',
    fontFamily: 'var(--font-family)',
    cursor: 'pointer',
    transition: 'border-color var(--motion-fast), color var(--motion-fast)',
  },
  pillButtonLooping: {
    color: 'var(--text-primary)',
  },
  speedPill: {
    fontFamily: 'var(--font-mono)',
    minWidth: '34px',
  },
  modeChip: {
    height: '22px',
    padding: '0 var(--space-3)',
    background: 'transparent',
    border: '1px solid var(--border)',
    borderRadius: 'var(--radius-pill)',
    color: 'var(--text-secondary)',
    fontSize: 'var(--font-size-xs)',
    fontFamily: 'var(--font-family)',
    cursor: 'pointer',
    transition: 'border-color var(--motion-fast), color var(--motion-fast)',
  },
  modeChipActive: {
    borderColor: 'var(--accent)',
    color: 'var(--text-primary)',
  },
} satisfies Record<string, React.CSSProperties>;
