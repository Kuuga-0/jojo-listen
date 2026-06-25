import { useEffect, useMemo, useState } from 'react';
import { invoke } from '@tauri-apps/api/core';
import {
  FolderOpen,
  GearSix,
  ArrowsIn,
  ArrowsOut,
  Play,
  FilmSlate,
} from '@phosphor-icons/react';
import { AnimatePresence, motion, useReducedMotion, type Transition } from 'motion/react';
import { NowPlayingStrip, type StripSurface } from './NowPlayingStrip';
import { SettingsPanel } from './SettingsPanel';
import { Onboarding } from './Onboarding';
import { LearningPanel } from './LearningPanel';
import type { VideoInfo } from '../hooks/useProgress';
import type { LineState } from '../hooks/useLearningState';
import type { ABLoopStatus } from '../hooks/useABLoop';
import type { PlaybackRate } from '../lib/player/video';
import type { SubtitleCue } from '../lib/subtitle/types';

const COLLAPSE_SETTING_KEY = 'popover_now_playing_collapsed';

export type PopoverSubscreen = 'library' | 'settings';

export type PopoverSurface = StripSurface;

export interface PopoverProps {
  currentVideo: VideoInfo | null;
  videoList: VideoInfo[];
  surface: PopoverSurface;
  isPlaying: boolean;
  currentTime: number;
  duration: number;
  onImportVideo: () => void;
  onVideoSelect: (video: VideoInfo) => void;
  onLaunchSurface: (target: PopoverSurface) => void;
  onPlayPause: () => void;
  onPrevSub: () => void;
  onNextSub: () => void;
  abLoopStatus: ABLoopStatus;
  abLoopATime: number | null;
  abLoopBTime: number | null;
  onABLoopAdvance: () => void;
  playbackRate: PlaybackRate;
  onCycleSpeed: () => void;
  /** Controlled subscreen. Parent may force settings open (e.g. tray menu). */
  subscreen?: PopoverSubscreen;
  /** Called whenever the user navigates between library and settings. */
  onSubscreenChange?: (next: PopoverSubscreen) => void;

  // ----- 100LS cockpit (rendered when a Clip is loaded) -----
  /** Current advisory Step (1..5). When provided with the setters below, the LearningPanel renders. */
  learningStep?: number;
  passCount?: number;
  passTarget?: number;
  lines?: Map<number, LineState>;
  /** Target-track cues, for Needs-work line text. */
  targetCues?: SubtitleCue[];
  onSetStep?: (step: number) => void;
  onAdjustPass?: (delta: number) => void;
  onSeekToCue?: (cueIndex: number) => void;
}

/**
 * Popover is the primary control surface of JoJo Listen.
 * 360 × 480 floating window, anchored under the menubar / above the tray icon.
 *
 * Renders two top-level screens:
 * - library (header + optional now-playing + action row + library list)
 * - settings (sub-screen with its own header)
 *
 * Collapse state for the now-playing strip is persisted in the SQLite
 * `settings` table under `popover_now_playing_collapsed`. First-launch
 * onboarding state (`onboarding_shown`) is also stored in the same table.
 */
export function Popover({
  currentVideo,
  videoList,
  surface,
  isPlaying,
  currentTime,
  duration,
  onImportVideo,
  onVideoSelect,
  onLaunchSurface,
  onPlayPause,
  onPrevSub,
  onNextSub,
  abLoopStatus,
  abLoopATime,
  abLoopBTime,
  onABLoopAdvance,
  playbackRate,
  onCycleSpeed,
  subscreen: subscreenProp,
  onSubscreenChange,
  learningStep,
  passCount,
  passTarget,
  lines,
  targetCues,
  onSetStep,
  onAdjustPass,
  onSeekToCue,
}: PopoverProps) {
  const prefersReducedMotion = useReducedMotion();
  const [collapsed, setCollapsed] = useState(false);
  const [internalSubscreen, setInternalSubscreen] = useState<PopoverSubscreen>('library');
  const subscreen = subscreenProp ?? internalSubscreen;
  const [onboardingActive, setOnboardingActive] = useState(false);

  const setSubscreen = (next: PopoverSubscreen) => {
    if (subscreenProp === undefined) {
      setInternalSubscreen(next);
    }
    onSubscreenChange?.(next);
  };

  useEffect(() => {
    let cancelled = false;
    invoke<string | null>('get_setting', { key: COLLAPSE_SETTING_KEY })
      .then((value) => {
        if (!cancelled && value === 'true') {
          setCollapsed(true);
        }
      })
      .catch((err) => {
        console.error('[Popover] failed to read collapse setting:', err);
      });
    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    let cancelled = false;
    invoke<boolean>('is_first_launch')
      .then((isFirst) => {
        if (!cancelled && isFirst) {
          setOnboardingActive(true);
        }
      })
      .catch((err) => {
        console.error('[Popover] failed to read first-launch state:', err);
      });
    return () => {
      cancelled = true;
    };
  }, []);

  const handleToggleCollapse = () => {
    const next = !collapsed;
    setCollapsed(next);
    invoke('set_setting', {
      key: COLLAPSE_SETTING_KEY,
      value: next ? 'true' : 'false',
    }).catch((err) => {
      console.error('[Popover] failed to persist collapse setting:', err);
    });
  };

  const handleDismissOnboarding = () => {
    setOnboardingActive(false);
    invoke('mark_onboarding_shown').catch((err) => {
      console.error('[Popover] failed to mark onboarding shown:', err);
    });
  };

  const transition: Transition = useMemo(
    () =>
      prefersReducedMotion
        ? { duration: 0.12, ease: 'linear' }
        : { type: 'spring', stiffness: 420, damping: 32 },
    [prefersReducedMotion],
  );

  const initial = prefersReducedMotion
    ? { opacity: 0 }
    : { opacity: 0, scale: 0.97 };
  const animate = prefersReducedMotion ? { opacity: 1 } : { opacity: 1, scale: 1 };
  const exit = prefersReducedMotion ? { opacity: 0 } : { opacity: 0, scale: 0.97 };

  const crossfadeTransition: Transition = prefersReducedMotion
    ? { duration: 0 }
    : { duration: 0.18, ease: 'easeOut' };

  const showStrip = currentVideo !== null && !collapsed;
  const showCollapsedHint = currentVideo !== null && collapsed;

  return (
    <motion.div
      key="popover"
      style={{ ...styles.root, transformOrigin: 'top center' }}
      initial={initial}
      animate={animate}
      exit={exit}
      transition={transition}
      data-testid="popover-root"
    >
      <PopoverNotch />

      <div style={styles.surface}>
        <AnimatePresence mode="wait" initial={false}>
          {subscreen === 'library' ? (
            <motion.div
              key="library"
              style={styles.screen}
              initial={{ opacity: 0 }}
              animate={{ opacity: 1 }}
              exit={{ opacity: 0 }}
              transition={crossfadeTransition}
              data-testid="popover-library-screen"
            >
              {onboardingActive && <Onboarding onDismiss={handleDismissOnboarding} />}

              <header style={styles.header} data-testid="popover-header">
                <span style={styles.title}>JoJo Listen</span>
                <div style={styles.headerActions}>
                  <button
                    type="button"
                    style={styles.iconButton}
                    onClick={handleToggleCollapse}
                    aria-label={collapsed ? 'Expand now playing' : 'Collapse now playing'}
                    data-testid="popover-collapse-toggle"
                  >
                    {collapsed ? (
                      <ArrowsOut weight="regular" size={16} />
                    ) : (
                      <ArrowsIn weight="regular" size={16} />
                    )}
                  </button>
                  <button
                    type="button"
                    style={styles.iconButton}
                    onClick={() => setSubscreen('settings')}
                    aria-label="Open settings"
                    data-testid="popover-settings-button"
                  >
                    <GearSix weight="regular" size={16} />
                  </button>
                </div>
              </header>

              {showStrip && (
                <NowPlayingStrip
                  videoTitle={currentVideo?.fileName ?? ''}
                  currentTime={currentTime}
                  duration={duration}
                  isPlaying={isPlaying}
                  onPlayPause={onPlayPause}
                  onPrevSub={onPrevSub}
                  onNextSub={onNextSub}
                  abLoopStatus={abLoopStatus}
                  abLoopATime={abLoopATime}
                  abLoopBTime={abLoopBTime}
                  onABLoopAdvance={onABLoopAdvance}
                  playbackRate={playbackRate}
                  onCycleSpeed={onCycleSpeed}
                  surface={surface}
                  onSwitchSurface={onLaunchSurface}
                />
              )}

              {showCollapsedHint && currentVideo && (
                <div style={styles.collapsedHint} data-testid="popover-collapsed-hint">
                  <Play weight="fill" size={12} color="var(--text-muted)" />
                  <span style={styles.collapsedHintText}>
                    {currentVideo.fileName} · {surface === 'mini' ? 'Mini' : 'Subtitle bar'} ·{' '}
                    <span style={styles.collapsedHintNumber}>{playbackRate}x</span>
                  </span>
                </div>
              )}

              {currentVideo &&
                learningStep !== undefined &&
                onSetStep &&
                onAdjustPass && (
                  <LearningPanel
                    step={learningStep}
                    passCount={passCount ?? 0}
                    passTarget={passTarget ?? 100}
                    lines={lines ?? new Map()}
                    cues={targetCues ?? []}
                    onSetStep={onSetStep}
                    onAdjustPass={onAdjustPass}
                    onSeekToCue={onSeekToCue}
                  />
                )}

              <div style={styles.actionRow}>
                <button
                  type="button"
                  style={styles.primaryButton}
                  onClick={onImportVideo}
                  data-testid="popover-import-button"
                >
                  <FolderOpen weight="regular" size={16} />
                  <span>Import video</span>
                </button>
                <div style={styles.actionRowSecondary}>
                  <button
                    type="button"
                    style={{
                      ...styles.secondaryPill,
                      ...(currentVideo ? {} : styles.secondaryPillDisabled),
                    }}
                    onClick={() => onLaunchSurface('mini')}
                    disabled={!currentVideo}
                    data-testid="popover-launch-mini"
                  >
                    Mini
                  </button>
                  <button
                    type="button"
                    style={{
                      ...styles.secondaryPill,
                      ...(currentVideo ? {} : styles.secondaryPillDisabled),
                    }}
                    onClick={() => onLaunchSurface('subtitle-bar')}
                    disabled={!currentVideo}
                    data-testid="popover-launch-bar"
                  >
                    Subtitle bar
                  </button>
                </div>
              </div>

              <div style={styles.librarySection} data-testid="popover-library">
                <div style={styles.libraryLabel}>Library</div>
                {videoList.length === 0 ? (
                  <div style={styles.emptyState} data-testid="popover-empty-state">
                    <FilmSlate weight="regular" size={28} color="var(--text-muted)" />
                    <span style={styles.emptyStateText}>
                      No videos yet. Import to start.
                    </span>
                  </div>
                ) : (
                  <ul style={styles.libraryList}>
                    {videoList.map((video, index) => {
                      const isCurrent = currentVideo?.id === video.id;
                      // Stagger the rows on first popover open only; capped so
                      // a long list never delays the last row past ~180ms.
                      const stagger = prefersReducedMotion
                        ? 0
                        : Math.min(index, 9) * 0.02;
                      return (
                        <motion.li
                          key={video.id}
                          style={{
                            ...styles.libraryRow,
                            ...(index > 0 ? styles.libraryRowDivided : {}),
                          }}
                          initial={
                            prefersReducedMotion
                              ? { opacity: 0 }
                              : { opacity: 0, y: 4 }
                          }
                          animate={
                            prefersReducedMotion
                              ? { opacity: 1 }
                              : { opacity: 1, y: 0 }
                          }
                          transition={{
                            duration: prefersReducedMotion ? 0 : 0.18,
                            delay: stagger,
                            ease: 'easeOut',
                          }}
                        >
                          <button
                            type="button"
                            className="jojo-library-row"
                            style={{
                              ...styles.libraryRowButton,
                              ...(isCurrent ? styles.libraryRowButtonCurrent : {}),
                            }}
                            onClick={() => onVideoSelect(video)}
                            data-testid={`popover-library-row-${video.id}`}
                            data-current={isCurrent ? 'true' : 'false'}
                          >
                            <span className="jojo-library-name" style={styles.libraryRowName}>
                              {video.fileName}
                            </span>
                            <span style={styles.libraryRowMeta}>
                              {video.watchCount} · {video.progressPercent}%
                            </span>
                            {/* Quiet data texture: a 1px Iris-soft underlay
                                tracking watch progress. Not a filled bar, not a
                                card. */}
                            <span
                              aria-hidden="true"
                              style={{
                                ...styles.libraryRowProgress,
                                width: `${Math.max(0, Math.min(100, video.progressPercent))}%`,
                              }}
                            />
                          </button>
                        </motion.li>
                      );
                    })}
                  </ul>
                )}
              </div>
            </motion.div>
          ) : (
            <motion.div
              key="settings"
              style={styles.screen}
              initial={{ opacity: 0 }}
              animate={{ opacity: 1 }}
              exit={{ opacity: 0 }}
              transition={crossfadeTransition}
              data-testid="popover-settings-screen"
            >
              <SettingsPanel onBack={() => setSubscreen('library')} />
            </motion.div>
          )}
        </AnimatePresence>
      </div>

      <style>{popoverGlobalStyles}</style>
    </motion.div>
  );
}

/**
 * Triangle notch SVG, top-center.
 * Note: Windows-side bottom-center variant TBD when Windows anchoring lands.
 */
function PopoverNotch() {
  return (
    <svg
      width={12}
      height={6}
      viewBox="0 0 12 6"
      style={styles.notch}
      aria-hidden="true"
    >
      <path
        d="M0 6 L6 0 L12 6 Z"
        fill="var(--bg-primary)"
        stroke="var(--border)"
        strokeWidth={1}
      />
    </svg>
  );
}

const popoverGlobalStyles = `
@keyframes jojo-ab-loop-pulse {
  from { opacity: 1; }
  to { opacity: 0.6; }
}
.jojo-library-row {
  box-shadow: inset 2px 0 0 transparent;
  transition: box-shadow var(--motion-fast);
}
.jojo-library-row:hover .jojo-library-name {
  color: var(--text-primary);
}
.jojo-library-row:hover {
  box-shadow: inset 2px 0 0 var(--accent);
}
.jojo-library-name {
  transition: color var(--motion-fast);
}
@media (prefers-reduced-motion: reduce) {
  .jojo-library-row,
  .jojo-library-name {
    transition: none;
  }
}
`;

const styles = {
  root: {
    position: 'relative',
    width: 'var(--chrome-popover-width)',
    height: 'var(--chrome-popover-height)',
  },
  notch: {
    position: 'absolute',
    top: '-6px',
    left: '50%',
    transform: 'translateX(-50%)',
    zIndex: 2,
  },
  surface: {
    width: '100%',
    height: '100%',
    display: 'flex',
    flexDirection: 'column',
    background: 'var(--bg-primary)',
    backdropFilter: 'var(--blur-lg)',
    WebkitBackdropFilter: 'var(--blur-lg)',
    border: '1px solid var(--border)',
    borderRadius: 'var(--radius-lg)',
    boxShadow: 'var(--shadow-popover)',
    overflow: 'hidden',
    position: 'relative',
  },
  screen: {
    width: '100%',
    height: '100%',
    display: 'flex',
    flexDirection: 'column',
    minHeight: 0,
  },
  header: {
    height: 'var(--chrome-title-bar-height)',
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'space-between',
    padding: '0 var(--space-4)',
    borderBottom: '1px solid var(--border)',
    flexShrink: 0,
  },
  title: {
    fontSize: 'var(--font-size-md)',
    fontWeight: 600,
    color: 'var(--text-primary)',
  },
  headerActions: {
    display: 'flex',
    alignItems: 'center',
    gap: 'var(--space-1)',
  },
  iconButton: {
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
  collapsedHint: {
    height: '20px',
    display: 'flex',
    alignItems: 'center',
    gap: 'var(--space-2)',
    padding: '0 var(--space-4)',
    borderBottom: '1px solid var(--border)',
    color: 'var(--text-muted)',
    fontSize: 'var(--font-size-sm)',
    flexShrink: 0,
  },
  collapsedHintText: {
    overflow: 'hidden',
    textOverflow: 'ellipsis',
    whiteSpace: 'nowrap',
    minWidth: 0,
  },
  collapsedHintNumber: {
    fontFamily: 'var(--font-mono)',
  },
  actionRow: {
    height: '56px',
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'space-between',
    gap: 'var(--space-2)',
    padding: '0 var(--space-4)',
    borderBottom: '1px solid var(--border)',
    flexShrink: 0,
  },
  primaryButton: {
    display: 'inline-flex',
    alignItems: 'center',
    gap: 'var(--space-2)',
    height: '32px',
    padding: '0 var(--space-3)',
    background: 'var(--input-bg)',
    border: '1px solid var(--border)',
    borderRadius: 'var(--radius-sm)',
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-md)',
    fontWeight: 500,
    fontFamily: 'var(--font-family)',
    cursor: 'pointer',
    transition: 'background-color var(--motion-fast)',
  },
  actionRowSecondary: {
    display: 'flex',
    gap: 'var(--space-2)',
  },
  secondaryPill: {
    height: '28px',
    padding: '0 var(--space-3)',
    background: 'transparent',
    border: '1px solid var(--border)',
    borderRadius: 'var(--radius-pill)',
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-sm)',
    fontFamily: 'var(--font-family)',
    cursor: 'pointer',
    transition: 'border-color var(--motion-fast)',
  },
  secondaryPillDisabled: {
    color: 'var(--text-muted)',
    cursor: 'not-allowed',
    opacity: 0.6,
  },
  librarySection: {
    flex: 1,
    display: 'flex',
    flexDirection: 'column',
    minHeight: 0,
    padding: 'var(--space-3) 0 0 0',
    overflow: 'hidden',
  },
  libraryLabel: {
    fontSize: 'var(--font-size-sm)',
    fontWeight: 600,
    color: 'var(--text-muted)',
    textTransform: 'uppercase',
    letterSpacing: '0.04em',
    padding: '0 var(--space-4) var(--space-2) var(--space-4)',
  },
  libraryList: {
    listStyle: 'none',
    margin: 0,
    padding: 0,
    overflowY: 'auto',
    flex: 1,
  },
  libraryRow: {
    margin: 0,
  },
  libraryRowDivided: {
    borderTop: '1px solid var(--border)',
  },
  libraryRowButton: {
    position: 'relative',
    display: 'flex',
    width: '100%',
    height: '36px',
    alignItems: 'center',
    justifyContent: 'space-between',
    background: 'transparent',
    border: 'none',
    padding: 'var(--space-2) var(--space-3) var(--space-2) var(--space-4)',
    color: 'var(--text-secondary)',
    fontSize: 'var(--font-size-md)',
    fontFamily: 'var(--font-family)',
    cursor: 'pointer',
    textAlign: 'left',
  },
  // The currently-loaded video carries a steady 2px Iris left-tick so the
  // user can find "what's playing" at a glance.
  libraryRowButtonCurrent: {
    boxShadow: 'inset 2px 0 0 var(--accent)',
  },
  libraryRowName: {
    overflow: 'hidden',
    textOverflow: 'ellipsis',
    whiteSpace: 'nowrap',
    minWidth: 0,
    flex: 1,
    marginRight: 'var(--space-2)',
  },
  libraryRowMeta: {
    fontFamily: 'var(--font-mono)',
    fontSize: 'var(--font-size-sm)',
    color: 'var(--text-secondary)',
    flexShrink: 0,
  },
  libraryRowProgress: {
    position: 'absolute',
    left: 0,
    bottom: 0,
    height: '1px',
    background: 'var(--accent-soft)',
    pointerEvents: 'none',
  },
  emptyState: {
    minHeight: '96px',
    display: 'flex',
    flexDirection: 'column',
    alignItems: 'center',
    justifyContent: 'center',
    gap: 'var(--space-2)',
    color: 'var(--text-muted)',
    fontSize: 'var(--font-size-md)',
    padding: 'var(--space-6) var(--space-4)',
  },
  emptyStateText: {
    color: 'var(--text-muted)',
    fontSize: 'var(--font-size-md)',
    textAlign: 'center',
  },
} satisfies Record<string, React.CSSProperties>;
