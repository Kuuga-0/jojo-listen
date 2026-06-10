import { useState, useRef, useCallback, useEffect, type ReactNode } from 'react';
import { open } from '@tauri-apps/plugin-dialog';
import { invoke } from '@tauri-apps/api/core';
import { listen, type UnlistenFn } from '@tauri-apps/api/event';
import { getCurrentWindow } from '@tauri-apps/api/window';
import { LogicalSize } from '@tauri-apps/api/dpi';
import { AnimatePresence } from 'motion/react';
import { Repeat } from '@phosphor-icons/react';
import { VideoPlayer, type VideoPlayerHandle } from './components/VideoPlayer';
import { SubtitleRenderer, type DisplayMode } from './components/SubtitleRenderer';
import { AnalysisCard } from './components/AnalysisCard';
import { StealthMode } from './components/StealthMode';
import { Popover, type PopoverSurface } from './components/Popover';
import { SettingsPanel } from './components/SettingsPanel';
import { ErrorBoundary } from './components/ErrorBoundary';
import { LoadingSpinner } from './components/LoadingSpinner';
import { ToastProvider, useToast } from './components/Toast';
import { ThemeProvider } from './theme';
import { useKeyboardShortcuts, type ShortcutCallbacks } from './hooks/useKeyboardShortcuts';
import { useGlobalShortcutEvents } from './hooks/useGlobalShortcutEvents';
import { useABLoop } from './hooks/useABLoop';
import { usePlaybackRate } from './hooks/usePlaybackRate';
import { useSubtitleAnalysis } from './hooks/useSubtitleAnalysis';
import { useProgress, type VideoInfo } from './hooks/useProgress';
import { useVideoSync } from './hooks/useVideoSync';
import { convertFileSrc } from './lib/player/video';
import type { SubtitleCue } from './lib/subtitle/types';
import './App.css';

type Surface = 'popover' | 'mini' | 'subtitle-bar';

const SURFACE_SIZES: Record<Exclude<Surface, 'popover'>, { width: number; height: number }> = {
  mini: { width: 480, height: 320 },
  'subtitle-bar': { width: 800, height: 100 },
};

function AppContent() {
  const playerRef = useRef<VideoPlayerHandle>(null);
  const videoElementRef = useRef<HTMLVideoElement | null>(null);

  const [surface, setSurface] = useState<Surface>('popover');
  const [popoverVisible, setPopoverVisible] = useState(true);
  const [currentVideo, setCurrentVideo] = useState<VideoInfo | null>(null);
  const [subtitleCues, setSubtitleCues] = useState<SubtitleCue[]>([]);
  const [displayMode] = useState<DisplayMode>('word-segmented');
  const [isClickThrough, setIsClickThrough] = useState(false);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [videoLoading, setVideoLoading] = useState(false);
  const [subtitleLoading] = useState(false);
  const [videoSrc, setVideoSrc] = useState<string | null>(null);
  const [duration, setDuration] = useState(0);
  const [isPlaying, setIsPlaying] = useState(false);

  const { currentTime, activeCueIndex } = useVideoSync({
    cues: subtitleCues,
    videoRef: videoElementRef,
  });

  const abLoop = useABLoop({
    videoRef: videoElementRef,
    cues: subtitleCues,
  });

  const playbackRate = usePlaybackRate({ videoRef: videoElementRef });

  const analysis = useSubtitleAnalysis({
    onPauseVideo: useCallback(() => {
      playerRef.current?.pause();
    }, []),
  });

  const progress = useProgress();

  useEffect(() => {
    progress.loadVideoList();
  }, [progress.loadVideoList]);

  useEffect(() => {
    if (surface !== 'popover' && currentVideo) {
      progress.loadProgress(currentVideo.id);
      progress.loadLoops(currentVideo.id);
    }
  }, [surface, currentVideo, progress.loadProgress, progress.loadLoops]);

  useEffect(() => {
    if (surface === 'popover' || !currentVideo) return;

    const interval = setInterval(() => {
      const time = playerRef.current?.getCurrentTime() ?? 0;
      if (time > 0) {
        progress.saveProgress(currentVideo.id, time, playbackRate.currentRate);
      }
    }, 5000);

    return () => clearInterval(interval);
  }, [surface, currentVideo, progress.saveProgress, playbackRate.currentRate]);

  // Track play state from the underlying video element so the popover and
  // now-playing strip can mirror it in real time.
  useEffect(() => {
    const video = videoElementRef.current;
    if (!video) return;
    const handlePlay = () => setIsPlaying(true);
    const handlePause = () => setIsPlaying(false);
    const handleDurationChange = () => setDuration(video.duration || 0);
    video.addEventListener('play', handlePlay);
    video.addEventListener('pause', handlePause);
    video.addEventListener('durationchange', handleDurationChange);
    return () => {
      video.removeEventListener('play', handlePlay);
      video.removeEventListener('pause', handlePause);
      video.removeEventListener('durationchange', handleDurationChange);
    };
  }, [videoSrc]);

  // Apply window-level decoration + always-on-top once on mount. Mini and
  // subtitle-bar transitions still rely on StealthMode for setSize.
  useEffect(() => {
    const win = getCurrentWindow();
    win.setDecorations(false).catch(() => {});
    win.setAlwaysOnTop(true).catch(() => {});
  }, []);

  // Resize the OS window when leaving the popover surface for a player
  // surface (mini or subtitle-bar). StealthMode also calls setSize, but it
  // mounts only when surface !== 'popover', so the first transition needs
  // an explicit call here too.
  useEffect(() => {
    if (surface === 'popover') return;
    const size = SURFACE_SIZES[surface];
    getCurrentWindow()
      .setSize(new LogicalSize(size.width, size.height))
      .catch((err) => {
        console.error('[App] failed to set surface size:', err);
      });
  }, [surface]);

  const handleImportVideo = useCallback(async () => {
    try {
      const selected = await open({
        multiple: false,
        filters: [{ name: 'Video Files', extensions: ['mp4', 'webm', 'mkv'] }],
      });

      if (selected) {
        setVideoLoading(true);
        const src = await convertFileSrc(selected);
        setVideoSrc(src);
        setSubtitleCues([]);
      }
    } catch (err) {
      console.error('Failed to open video:', err);
    } finally {
      setVideoLoading(false);
    }
  }, []);

  const launchSurface = useCallback((target: PopoverSurface) => {
    setSurface(target);
    setPopoverVisible(false);
  }, []);

  const handleVideoSelect = useCallback(
    (video: VideoInfo) => {
      setCurrentVideo(video);
      setVideoSrc(null);
      setSubtitleCues([]);
      launchSurface('mini');
    },
    [launchSurface],
  );

  const togglePopover = useCallback(() => {
    setPopoverVisible((v) => !v);
    // Calling the Rust toggle keeps OS-window visibility in sync with the
    // React-side animated mount. The frontend never tries to drive
    // setVisible on the window directly.
    invoke('toggle_popover').catch((err) => {
      console.error('[App] toggle_popover invoke failed:', err);
    });
  }, []);

  const handleWordClick = useCallback(
    (word: string, cue: SubtitleCue) => {
      analysis.analyzeWord(word, cue, subtitleCues);
    },
    [analysis.analyzeWord, subtitleCues],
  );

  const cyclePlayerSurface = useCallback(() => {
    setSurface((prev) => {
      if (prev === 'popover') return 'mini';
      return prev === 'mini' ? 'subtitle-bar' : 'mini';
    });
  }, []);

  const toggleClickThrough = useCallback(() => {
    setIsClickThrough((prev) => !prev);
  }, []);

  const advanceABLoop = useCallback(() => {
    switch (abLoop.status) {
      case 'idle':
        abLoop.setAPoint(videoElementRef.current?.currentTime ?? 0);
        break;
      case 'a_set':
        abLoop.setBPoint(videoElementRef.current?.currentTime ?? 0);
        break;
      case 'ab_set':
        abLoop.startLoop();
        break;
      case 'looping':
        abLoop.stopLoop();
        break;
    }
  }, [abLoop]);

  const cycleSpeed = useCallback(() => {
    playbackRate.increaseSpeed();
  }, [playbackRate]);

  const shortcutCallbacks: ShortcutCallbacks = {
    onPlayPause: useCallback(() => {
      const player = playerRef.current;
      if (!player) return;
      const video = videoElementRef.current;
      if (!video) return;
      if (video.paused) {
        player.play();
      } else {
        player.pause();
      }
    }, []),

    onSeekBackward: useCallback(() => {
      const video = videoElementRef.current;
      if (video) {
        video.currentTime = Math.max(0, video.currentTime - 5);
      }
    }, []),

    onSeekForward: useCallback(() => {
      const video = videoElementRef.current;
      if (video) {
        video.currentTime += 5;
      }
    }, []),

    onPreviousSubtitle: useCallback(() => {
      if (activeCueIndex > 0) {
        const video = videoElementRef.current;
        if (video) {
          video.currentTime = subtitleCues[activeCueIndex - 1].startTime;
        }
      }
    }, [activeCueIndex, subtitleCues]),

    onNextSubtitle: useCallback(() => {
      if (activeCueIndex < subtitleCues.length - 1) {
        const video = videoElementRef.current;
        if (video) {
          video.currentTime = subtitleCues[activeCueIndex + 1].startTime;
        }
      }
    }, [activeCueIndex, subtitleCues]),

    onSetAPoint: useCallback(() => {
      const time = videoElementRef.current?.currentTime ?? 0;
      abLoop.setAPoint(time);
    }, [abLoop]),

    onSetBPoint: useCallback(() => {
      const time = videoElementRef.current?.currentTime ?? 0;
      abLoop.setBPoint(time);
    }, [abLoop]),

    onToggleABLoop: useCallback(() => {
      if (abLoop.status === 'ab_set') {
        abLoop.startLoop();
      } else if (abLoop.status === 'looping') {
        abLoop.stopLoop();
      }
    }, [abLoop]),

    onClearABLoop: useCallback(() => {
      abLoop.clearLoop();
    }, [abLoop]),

    onDecreaseSpeed: useCallback(() => {
      playbackRate.decreaseSpeed();
    }, [playbackRate]),

    onIncreaseSpeed: useCallback(() => {
      playbackRate.increaseSpeed();
    }, [playbackRate]),

    onEscape: useCallback(() => {
      if (analysis.analysisResponse || analysis.isLoading) {
        analysis.closeAnalysis();
      } else if (settingsOpen) {
        setSettingsOpen(false);
      }
    }, [analysis, settingsOpen]),

    onToggleStealth: cyclePlayerSurface,

    onToggleClickThrough: toggleClickThrough,

    onOpenSettings: useCallback(() => {
      setSettingsOpen(true);
    }, []),
  };

  const { osdMessage } = useKeyboardShortcuts(shortcutCallbacks);

  useGlobalShortcutEvents({
    callbacks: shortcutCallbacks,
    onTogglePopover: togglePopover,
  });

  // Tray + global events that drive surface/popover state.
  useEffect(() => {
    const unlisteners: UnlistenFn[] = [];
    let cancelled = false;
    const subscribe = async () => {
      const pairs: Array<[string, () => void]> = [
        ['tray://toggle-popover', () => setPopoverVisible((v) => !v)],
        ['tray://show-popover', () => setPopoverVisible(true)],
        ['tray://surface-mini', () => launchSurface('mini')],
        ['tray://surface-subtitle-bar', () => launchSurface('subtitle-bar')],
        ['tray://open-settings', () => setSettingsOpen(true)],
      ];
      for (const [name, handler] of pairs) {
        const unlisten = await listen(name, handler);
        if (cancelled) {
          unlisten();
        } else {
          unlisteners.push(unlisten);
        }
      }
      const visibilityUnlisten = await listen<boolean>(
        'popover://visibility-changed',
        (event) => {
          setPopoverVisible(event.payload);
        },
      );
      if (cancelled) {
        visibilityUnlisten();
      } else {
        unlisteners.push(visibilityUnlisten);
      }
    };
    subscribe().catch((err) => {
      console.error('[App] tray subscription failed:', err);
    });
    return () => {
      cancelled = true;
      for (const fn of unlisteners) fn();
    };
  }, [launchSurface]);

  const renderOsd = () => {
    const messages = [osdMessage, abLoop.osdMessage, playbackRate.osdMessage].filter(
      (m): m is string => m !== null,
    );
    if (messages.length === 0) return null;
    return (
      <div style={styles.osd} data-testid="osd-message">
        {messages[messages.length - 1]}
      </div>
    );
  };

  const renderPopoverLayer = () => (
    <AnimatePresence>
      {popoverVisible && surface === 'popover' && (
        <Popover
          currentVideo={currentVideo}
          videoList={progress.videoList}
          surface={surface === 'popover' ? 'mini' : surface}
          isPlaying={isPlaying}
          currentTime={currentTime}
          duration={duration}
          onImportVideo={handleImportVideo}
          onVideoSelect={handleVideoSelect}
          onLaunchSurface={launchSurface}
          onOpenSettings={() => setSettingsOpen(true)}
          onPlayPause={shortcutCallbacks.onPlayPause}
          onPrevSub={shortcutCallbacks.onPreviousSubtitle}
          onNextSub={shortcutCallbacks.onNextSubtitle}
          abLoopStatus={abLoop.status}
          abLoopATime={abLoop.aTime}
          abLoopBTime={abLoop.bTime}
          onABLoopAdvance={advanceABLoop}
          playbackRate={playbackRate.currentRate}
          onCycleSpeed={cycleSpeed}
        />
      )}
    </AnimatePresence>
  );

  const renderPlayer = () => {
    if (surface === 'popover') return null;
    return (
      <div style={styles.playerContainer} data-testid="player-page">
        {renderOsd()}

        <StealthMode
          currentMode={surface}
          onModeChange={(m) => {
            if (m === 'normal') {
              setSurface('popover');
              setPopoverVisible(true);
            } else {
              setSurface(m);
            }
          }}
          isClickThrough={isClickThrough}
          onToggleClickThrough={toggleClickThrough}
          subtitleContent={
            subtitleCues.length > 0 ? (
              <SubtitleRenderer
                cues={subtitleCues}
                activeCueIndex={activeCueIndex}
                currentTime={currentTime}
                displayMode={displayMode}
                onWordClick={handleWordClick}
              />
            ) : undefined
          }
        >
          <div style={styles.playerWrapper}>
            <VideoPlayer ref={playerRef} />

            {videoLoading && <LoadingSpinner message="Loading video..." />}
            {subtitleLoading && <LoadingSpinner message="Loading subtitles..." />}

            {abLoop.status !== 'idle' && (
              <div style={styles.abLoopIndicator} data-testid="ab-loop-indicator">
                {abLoop.status === 'a_set' && `A: ${abLoop.aTime?.toFixed(1)}s`}
                {abLoop.status === 'ab_set' &&
                  `A: ${abLoop.aTime?.toFixed(1)}s → B: ${abLoop.bTime?.toFixed(1)}s`}
                {abLoop.status === 'looping' && (
                  <>
                    <Repeat weight="regular" size={16} />{' '}
                    {`A: ${abLoop.aTime?.toFixed(1)}s → B: ${abLoop.bTime?.toFixed(1)}s`}
                  </>
                )}
              </div>
            )}

            <div style={styles.playbackRateIndicator} data-testid="playback-rate-indicator">
              {playbackRate.currentRate}x
            </div>
          </div>
        </StealthMode>

        {(analysis.analysisResponse || analysis.isLoading || analysis.error) && (
          <AnalysisCard
            response={analysis.analysisResponse}
            isLoading={analysis.isLoading}
            error={analysis.error}
            onClose={analysis.closeAnalysis}
            onRetry={analysis.retry}
          />
        )}

        <SettingsPanel isOpen={settingsOpen} onClose={() => setSettingsOpen(false)} />
      </div>
    );
  };

  // Bind the bare <video> element to videoElementRef whenever the player
  // surface mounts/unmounts a new VideoPlayer. The dependency array avoids
  // the (small) cost of querying the DOM on every render.
  useEffect(() => {
    if (surface === 'popover') {
      videoElementRef.current = null;
      return;
    }
    const video = document.querySelector<HTMLVideoElement>('video');
    if (video) {
      videoElementRef.current = video;
    }
  }, [surface, videoSrc]);

  return (
    <div style={styles.appRoot} data-testid="app-root">
      {surface === 'popover' ? renderPopoverLayer() : renderPlayer()}
      {surface === 'popover' && settingsOpen && (
        <SettingsPanel isOpen={settingsOpen} onClose={() => setSettingsOpen(false)} />
      )}
    </div>
  );
}

function GlobalErrorHandler({ children }: { children: ReactNode }) {
  const { addToast } = useToast();

  useEffect(() => {
    const handleUnhandledRejection = (event: PromiseRejectionEvent) => {
      console.error('[GlobalErrorHandler] Unhandled promise rejection:', event.reason);
      const message =
        event.reason instanceof Error
          ? event.reason.message
          : String(event.reason ?? 'An unexpected error occurred');
      addToast('error', `Unexpected error: ${message}`);
      event.preventDefault();
    };

    window.addEventListener('unhandledrejection', handleUnhandledRejection);
    return () => {
      window.removeEventListener('unhandledrejection', handleUnhandledRejection);
    };
  }, [addToast]);

  return <>{children}</>;
}

function App() {
  return (
    <ThemeProvider>
      <ToastProvider>
        <ErrorBoundary>
          <GlobalErrorHandler>
            <AppContent />
          </GlobalErrorHandler>
        </ErrorBoundary>
      </ToastProvider>
    </ThemeProvider>
  );
}

const styles: Record<string, React.CSSProperties> = {
  appRoot: {
    width: '100%',
    height: '100vh',
    color: 'var(--text-primary)',
  },
  playerContainer: {
    position: 'relative',
    width: '100%',
    height: '100vh',
    overflow: 'hidden',
  },
  playerWrapper: {
    display: 'flex',
    flexDirection: 'column',
    height: '100%',
  },
  osd: {
    position: 'fixed',
    top: '20px',
    left: '50%',
    transform: 'translateX(-50%)',
    padding: '8px 20px',
    backgroundColor: 'var(--overlay)',
    color: 'var(--text-primary)',
    borderRadius: 'var(--radius-pill)',
    fontSize: 'var(--font-size-md)',
    fontWeight: 500,
    zIndex: 300,
    pointerEvents: 'none',
  },
  abLoopIndicator: {
    position: 'absolute',
    bottom: '80px',
    left: '12px',
    padding: '4px 12px',
    border: '1px solid var(--border)',
    color: 'var(--accent)',
    borderRadius: 'var(--radius-pill)',
    fontSize: 'var(--font-size-sm)',
    fontWeight: 500,
  },
  playbackRateIndicator: {
    position: 'absolute',
    bottom: '80px',
    right: '12px',
    padding: '4px 12px',
    backgroundColor: 'var(--overlay)',
    color: 'var(--text-primary)',
    borderRadius: 'var(--radius-pill)',
    fontSize: 'var(--font-size-sm)',
    fontFamily: 'var(--font-mono)',
    fontWeight: 500,
  },
};

export default App;
