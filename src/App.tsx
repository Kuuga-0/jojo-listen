import { useState, useRef, useCallback, useEffect, useMemo, type ReactNode } from 'react';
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
import { PlayerSurface } from './components/PlayerSurface';
import { Popover, type PopoverSubscreen, type PopoverSurface } from './components/Popover';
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
import { useLearningState } from './hooks/useLearningState';
import { useNativeTranslation } from './hooks/useNativeTranslation';
import { usePassTracking } from './hooks/usePassTracking';
import { useVideoSync } from './hooks/useVideoSync';
import { convertFileSrc, readTextFile } from './lib/player/video';
import { setMainWindowVisible } from './lib/stealth';
import { detectSubtitleFormat, parseSubtitle } from './lib/subtitle';
import type { SubtitleCue } from './lib/subtitle/types';
import './App.css';

type Surface = 'popover' | 'mini' | 'subtitle-bar';

/** Which subtitle track(s) are shown — the 100LS Off/Native/Target/Dual toggle. */
type SubtitleMode = 'off' | 'native' | 'target' | 'dual';

const SUBTITLE_MODE_ORDER: SubtitleMode[] = ['off', 'native', 'target', 'dual'];
const SUBTITLE_MODE_LABEL: Record<SubtitleMode, string> = {
  off: 'Subtitles: Off',
  native: 'Subtitles: Native',
  target: 'Subtitles: Target',
  dual: 'Subtitles: Dual',
};

/** The advisory default subtitle mode for each 100LS Step (overridable). */
function defaultSubtitleModeForStep(step: number): SubtitleMode {
  switch (step) {
    case 1:
      return 'off'; // blind watch
    case 2:
      return 'native'; // grasp the plot
    case 3:
    case 4:
      return 'target'; // target subs + lookup / shadowing
    case 5:
      return 'off'; // subtitle-off ×100
    default:
      return 'target';
  }
}

/** Raw `videos` row as returned by the Rust `get_video_by_path` command. */
interface VideoRow {
  id: number;
  file_path: string;
  file_name: string;
  current_step: number;
  pass_count: number;
  pass_target: number;
}

/** Raw `subtitles` row as returned by the Rust `get_subtitles` command. */
interface SubtitleRow {
  id: number;
  video_id: number;
  format: string;
  language: string | null;
  content_raw: string;
  role: string | null;
  is_generated: boolean;
}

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
  const [nativeCues, setNativeCues] = useState<SubtitleCue[]>([]);
  const [subtitleMode, setSubtitleMode] = useState<SubtitleMode>('target');
  const [isClickThrough, setIsClickThrough] = useState(false);
  const [popoverSubscreen, setPopoverSubscreen] = useState<PopoverSubscreen>('library');
  const [videoLoading, setVideoLoading] = useState(false);
  const [subtitleLoading] = useState(false);
  const [videoSrc, setVideoSrc] = useState<string | null>(null);
  const [duration, setDuration] = useState(0);
  const [isPlaying, setIsPlaying] = useState(false);
  const [overlayOpacity, setOverlayOpacity] = useState(1);
  const [drillMode, setDrillMode] = useState(false);

  const { currentTime, activeCueIndex } = useVideoSync({
    cues: subtitleCues,
    videoRef: videoElementRef,
  });

  // Step-4 Drill mode wiring: the A–B loop counts one Drill per wrap for the
  // line currently being drilled. Read through refs so the loop callback stays
  // stable while drillMode / clip / cue change.
  const drillModeRef = useRef(false);
  drillModeRef.current = drillMode;
  const drilledCueRef = useRef(-1);
  const onDrillLoopRef = useRef<() => void>(() => {});

  const abLoop = useABLoop({
    videoRef: videoElementRef,
    cues: subtitleCues,
    onLoop: () => onDrillLoopRef.current(),
  });

  const playbackRate = usePlaybackRate({ videoRef: videoElementRef });

  const analysis = useSubtitleAnalysis({
    onPauseVideo: useCallback(() => {
      playerRef.current?.pause();
    }, []),
  });

  const progress = useProgress();
  const learning = useLearningState();

  // Latest Clip id for listeners bound to the raw <video> element, so they can
  // act on the current Clip without re-binding on every change.
  const currentVideoIdRef = useRef<number | null>(currentVideo?.id ?? null);
  currentVideoIdRef.current = currentVideo?.id ?? null;
  // A cue start-time waiting to be applied once a player surface mounts (used by
  // the Needs-work review, which can be triggered from the popover).
  const pendingSeekRef = useRef<number | null>(null);

  // Count a Drill against the line under the loop, whenever the A–B loop wraps.
  onDrillLoopRef.current = () => {
    const id = currentVideoIdRef.current;
    if (drillModeRef.current && id != null && drilledCueRef.current >= 0) {
      learning.incrementDrill(id, drilledCueRef.current);
    }
  };

  useEffect(() => {
    progress.loadVideoList();
  }, [progress.loadVideoList]);

  useEffect(() => {
    if (surface !== 'popover' && currentVideo) {
      progress.loadProgress(currentVideo.id);
      progress.loadLoops(currentVideo.id);
    }
  }, [surface, currentVideo, progress.loadProgress, progress.loadLoops]);

  // Overlay opacity (covert blend-in). Re-read whenever a player surface opens
  // so a Settings change takes effect on the next launch.
  useEffect(() => {
    if (surface === 'popover') return;
    invoke<string | null>('get_setting', { key: 'overlay_opacity' })
      .then((v) => {
        const n = v != null ? parseFloat(v) : 1;
        if (!Number.isNaN(n)) setOverlayOpacity(Math.min(1, Math.max(0.1, n)));
      })
      .catch(() => {});
  }, [surface]);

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

  // App owns all OS-window calls. All three surfaces are borderless and
  // always-on-top; only setSize changes per surface. PlayerSurface itself
  // is a pure presentational component.
  useEffect(() => {
    const win = getCurrentWindow();
    win.setDecorations(false).catch(() => {});
    win.setAlwaysOnTop(true).catch(() => {});
  }, []);

  // Resize the OS window when leaving the popover surface for a player
  // surface (mini or subtitle-bar).
  useEffect(() => {
    if (surface === 'popover') return;
    const size = SURFACE_SIZES[surface];
    getCurrentWindow()
      .setSize(new LogicalSize(size.width, size.height))
      .catch((err) => {
        console.error('[App] failed to set surface size:', err);
      });
  }, [surface]);

  const launchSurface = useCallback((target: PopoverSurface) => {
    setSurface(target);
    setPopoverVisible(false);
  }, []);

  // Read + parse a subtitle file by path. Returns the parsed cues alongside the
  // raw content/format so callers can persist the track.
  const readSubtitleFile = useCallback(
    async (
      path: string,
    ): Promise<{ cues: SubtitleCue[]; content: string; format: string } | null> => {
      const content = await readTextFile(path);
      const format = detectSubtitleFormat(content);
      if (!format) return null;
      return { cues: parseSubtitle(content, format), content, format };
    },
    [],
  );

  // Load a Clip's persisted subtitle tracks into the player. Picks the Target
  // track as the clickable line and the Native track (if any) for translation.
  const loadSubtitlesForVideo = useCallback(async (videoId: number) => {
    try {
      const rows = await invoke<SubtitleRow[]>('get_subtitles', { videoId });
      const target =
        rows.find((r) => r.role === 'target') ?? rows.find((r) => r.role == null) ?? null;
      const native = rows.find((r) => r.role === 'native') ?? null;

      const parseRow = (row: SubtitleRow | null): SubtitleCue[] => {
        if (!row) return [];
        const format = detectSubtitleFormat(row.content_raw);
        return format ? parseSubtitle(row.content_raw, format) : [];
      };

      setSubtitleCues(parseRow(target));
      setNativeCues(parseRow(native));
    } catch (err) {
      console.error('Failed to load subtitles:', err);
      setSubtitleCues([]);
      setNativeCues([]);
    }
  }, []);

  const handleImportVideo = useCallback(async () => {
    try {
      const selected = await open({
        multiple: false,
        filters: [{ name: 'Video Files', extensions: ['mp4', 'webm', 'mkv'] }],
      });
      if (!selected || typeof selected !== 'string') return;

      setVideoLoading(true);
      const fileName = selected.split(/[\\/]/).pop() ?? selected;

      // Persist (or reuse) the Clip row so its 100LS state can accrue.
      const existing = await invoke<VideoRow | null>('get_video_by_path', {
        filePath: selected,
      });
      const videoId = existing
        ? existing.id
        : await invoke<number>('insert_video', { filePath: selected, fileName });

      const src = await convertFileSrc(selected);
      setVideoSrc(src);
      setSubtitleCues([]);
      setNativeCues([]);

      // Offer to attach a Target-language (the language being learned) subtitle
      // for this Clip — the clickable, lookup-able line.
      const selectedSub = await open({
        multiple: false,
        title: 'Optional: attach a target-language subtitle (the one you are learning)',
        filters: [{ name: 'Subtitle Files', extensions: ['srt', 'ass'] }],
      });
      if (selectedSub && typeof selectedSub === 'string') {
        const parsed = await readSubtitleFile(selectedSub);
        if (parsed) {
          setSubtitleCues(parsed.cues);
          await invoke('insert_subtitle', {
            videoId,
            format: parsed.format,
            language: null,
            contentRaw: parsed.content,
            role: 'target',
            isGenerated: false,
          });
        }
      }

      // Optionally attach a real Native-language subtitle too (ADR-0002). Most
      // clips ship only a Target track, so this is a second, optional pick; when
      // it is skipped the Native view falls back to per-line LLM translation.
      const selectedNativeSub = await open({
        multiple: false,
        title: 'Optional: attach a native-language subtitle (skip to auto-translate)',
        filters: [{ name: 'Subtitle Files', extensions: ['srt', 'ass'] }],
      });
      if (selectedNativeSub && typeof selectedNativeSub === 'string') {
        const parsedNative = await readSubtitleFile(selectedNativeSub);
        if (parsedNative) {
          setNativeCues(parsedNative.cues);
          await invoke('insert_subtitle', {
            videoId,
            format: parsedNative.format,
            language: null,
            contentRaw: parsedNative.content,
            role: 'native',
            isGenerated: false,
          });
        }
      }

      const seedStep = existing?.current_step ?? 1;
      const seedVideo: VideoInfo = {
        id: videoId,
        fileName,
        filePath: selected,
        watchCount: 0,
        lastWatchedAt: null,
        progressPercent: 0,
        currentStep: seedStep,
        passCount: existing?.pass_count ?? 0,
        passTarget: existing?.pass_target ?? 100,
        needsWorkCount: 0,
      };
      setCurrentVideo(seedVideo);
      setSubtitleMode(defaultSubtitleModeForStep(seedStep));
      await learning.load(videoId, {
        currentStep: seedStep,
        passCount: seedVideo.passCount,
        passTarget: seedVideo.passTarget,
      });
      await progress.loadVideoList();
      launchSurface('mini');
    } catch (err) {
      console.error('Failed to import video:', err);
    } finally {
      setVideoLoading(false);
    }
  }, [readSubtitleFile, learning, progress, launchSurface]);

  const handleVideoSelect = useCallback(
    async (video: VideoInfo) => {
      setCurrentVideo(video);
      setSubtitleCues([]);
      setNativeCues([]);
      setSubtitleMode(defaultSubtitleModeForStep(video.currentStep));
      launchSurface('mini');
      try {
        const src = await convertFileSrc(video.filePath);
        setVideoSrc(src);
        await loadSubtitlesForVideo(video.id);
        await learning.load(video.id, {
          currentStep: video.currentStep,
          passCount: video.passCount,
          passTarget: video.passTarget,
        });
      } catch (err) {
        console.error('Failed to load selected clip:', err);
      }
    },
    [launchSurface, loadSubtitlesForVideo, learning],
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

  const cycleSubtitleMode = useCallback(() => {
    setSubtitleMode((prev) => {
      const idx = SUBTITLE_MODE_ORDER.indexOf(prev);
      return SUBTITLE_MODE_ORDER[(idx + 1) % SUBTITLE_MODE_ORDER.length];
    });
  }, []);

  // Boss-key (panic): one shortcut hides every surface AND pauses AND mutes;
  // the same shortcut restores the prior window, mute state, and playback.
  const panicRef = useRef({ active: false, wasPlaying: false, wasMuted: false });
  const handlePanicHide = useCallback(() => {
    const video = videoElementRef.current;
    const st = panicRef.current;
    if (!st.active) {
      if (video) {
        st.wasPlaying = !video.paused;
        st.wasMuted = video.muted;
        video.pause();
        video.muted = true;
      }
      st.active = true;
      setPopoverVisible(false);
      setMainWindowVisible(false).catch(() => {});
    } else {
      st.active = false;
      setMainWindowVisible(true).catch(() => {});
      if (video) {
        video.muted = st.wasMuted;
        if (st.wasPlaying) void video.play().catch(() => {});
      }
    }
  }, []);

  // Audio-only (ghost): hide the window but keep audio playing — for Step-1
  // blind listening and Step-5 by-ear shadowing with no on-screen footprint.
  const audioOnlyRef = useRef(false);
  const handleToggleAudioOnly = useCallback(() => {
    const next = !audioOnlyRef.current;
    audioOnlyRef.current = next;
    if (next) setPopoverVisible(false);
    setMainWindowVisible(!next).catch(() => {});
  }, []);

  // Drill mode (Step 4): auto-loop a single line. Snapping the A–B loop to a
  // cue and starting it works because setAPoint → setBPoint → startLoop are
  // composed functional state updates that resolve in order.
  const snapDrillToCue = useCallback(
    (index: number) => {
      const cue = subtitleCues[index];
      if (!cue) return;
      drilledCueRef.current = index;
      abLoop.setAPoint(cue.startTime);
      abLoop.setBPoint(cue.endTime);
      abLoop.startLoop();
    },
    [subtitleCues, abLoop],
  );

  const handleToggleDrillMode = useCallback(() => {
    setDrillMode((on) => {
      if (!on) {
        if (activeCueIndex >= 0) snapDrillToCue(activeCueIndex);
        return true;
      }
      abLoop.clearLoop();
      drilledCueRef.current = -1;
      return false;
    });
  }, [activeCueIndex, snapDrillToCue, abLoop]);

  // Mark / unmark the current line as Needs-work (待加强).
  const toggleNeedsWorkCurrent = useCallback(() => {
    if (currentVideo && activeCueIndex >= 0) {
      learning.toggleNeedsWork(currentVideo.id, activeCueIndex);
    }
  }, [currentVideo, activeCueIndex, learning]);

  // Set the Clip's advisory Step, and follow it with the Step's default
  // subtitle mode (overridable afterwards with the `c` shortcut).
  const handleSetStep = useCallback(
    (s: number) => {
      if (!currentVideo) return;
      learning.setStep(currentVideo.id, s);
      setSubtitleMode(defaultSubtitleModeForStep(s));
    },
    [currentVideo, learning],
  );

  const handleAdjustPass = useCallback(
    (delta: number) => {
      if (currentVideo) learning.adjustPass(currentVideo.id, delta);
    },
    [currentVideo, learning],
  );

  // Jump playback to a cue (Needs-work review). If a player surface is live,
  // seek immediately; otherwise stash the time and launch the mini surface,
  // where the binding effect applies it once the video loads.
  const handleSeekToCue = useCallback(
    (cueIndex: number) => {
      const cue = subtitleCues[cueIndex];
      if (!cue) return;
      const video = videoElementRef.current;
      if (video && surface !== 'popover') {
        video.currentTime = cue.startTime;
        void video.play().catch(() => {});
      } else {
        pendingSeekRef.current = cue.startTime;
        launchSurface('mini');
      }
    },
    [subtitleCues, surface, launchSurface],
  );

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
        const newIndex = activeCueIndex - 1;
        if (drillMode) {
          snapDrillToCue(newIndex);
        } else {
          const video = videoElementRef.current;
          if (video) video.currentTime = subtitleCues[newIndex].startTime;
        }
      }
    }, [activeCueIndex, subtitleCues, drillMode, snapDrillToCue]),

    onNextSubtitle: useCallback(() => {
      if (activeCueIndex < subtitleCues.length - 1) {
        const newIndex = activeCueIndex + 1;
        if (drillMode) {
          snapDrillToCue(newIndex);
        } else {
          const video = videoElementRef.current;
          if (video) video.currentTime = subtitleCues[newIndex].startTime;
        }
      }
    }, [activeCueIndex, subtitleCues, drillMode, snapDrillToCue]),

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
      } else if (popoverSubscreen === 'settings') {
        setPopoverSubscreen('library');
      }
    }, [analysis, popoverSubscreen]),

    onToggleStealth: cyclePlayerSurface,

    onToggleClickThrough: toggleClickThrough,

    onOpenSettings: useCallback(() => {
      setSurface('popover');
      setPopoverVisible(true);
      setPopoverSubscreen('settings');
    }, []),

    onCycleSubtitleMode: cycleSubtitleMode,

    onToggleDrillMode: handleToggleDrillMode,

    onToggleNeedsWork: toggleNeedsWorkCurrent,

    onPanicHide: handlePanicHide,

    onToggleAudioOnly: handleToggleAudioOnly,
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
      // NB: `tray://toggle-popover` (emitted on left-click) is intentionally
      // NOT handled here. Rust's tray-click handler already calls
      // `tray::toggle_popover`, which shows/hides the OS window and emits
      // `popover://visibility-changed` — the single source of truth for
      // `popoverVisible` (see the listener below). Flipping popoverVisible here
      // too toggled it a second time per click, landing on `false` while the
      // window stayed visible → a blank white popover.
      const pairs: Array<[string, () => void]> = [
        ['tray://show-popover', () => setPopoverVisible(true)],
        ['tray://surface-mini', () => launchSurface('mini')],
        ['tray://surface-subtitle-bar', () => launchSurface('subtitle-bar')],
        ['tray://open-settings', () => {
          setSurface('popover');
          setPopoverVisible(true);
          setPopoverSubscreen('settings');
        }],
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

  // Hybrid Native subtitle: when Native/Dual is requested but no real Native
  // track exists, lazily LLM-translate the active line (ADR-0002).
  const targetActiveCue =
    activeCueIndex >= 0 && activeCueIndex < subtitleCues.length
      ? subtitleCues[activeCueIndex]
      : null;
  const needsLlmNative =
    (subtitleMode === 'native' || subtitleMode === 'dual') &&
    nativeCues.length === 0 &&
    subtitleCues.length > 0;
  const llmNativeMap = useNativeTranslation({
    activeCue: targetActiveCue,
    enabled: needsLlmNative,
  });

  // Active cue index within the Native track (the target index from
  // useVideoSync does not apply when Native cues are rendered).
  const nativeActiveIndex = useMemo(() => {
    if (nativeCues.length === 0) return -1;
    return nativeCues.findIndex(
      (c) => currentTime >= c.startTime && currentTime < c.endTime,
    );
  }, [nativeCues, currentTime]);

  // For Dual mode, map each Target cue's text to the Native cue that overlaps
  // its time range, so the renderer can show the translation beneath.
  const dualTranslationMap = useMemo(() => {
    if (subtitleMode !== 'dual' || nativeCues.length === 0) return undefined;
    const map = new Map<string, string>();
    for (const t of subtitleCues) {
      const mid = (t.startTime + t.endTime) / 2;
      const n = nativeCues.find((nc) => mid >= nc.startTime && mid < nc.endTime);
      if (n) map.set(t.text, n.text);
    }
    return map;
  }, [subtitleMode, subtitleCues, nativeCues]);

  // Resolve the subtitle mode into concrete renderer inputs. `null` = Off.
  const subtitleRender = useMemo(() => {
    switch (subtitleMode) {
      case 'off':
        return null;
      case 'native':
        // Real Native track → pure native line. Otherwise show the Target line
        // (non-clickable) with the LLM-generated native translation beneath.
        return nativeCues.length
          ? {
              cues: nativeCues,
              activeCueIndex: nativeActiveIndex,
              displayMode: 'plain' as DisplayMode,
              clickable: false,
              translationMap: undefined,
            }
          : {
              cues: subtitleCues,
              activeCueIndex,
              displayMode: 'plain-translation' as DisplayMode,
              clickable: false,
              translationMap: llmNativeMap,
            };
      case 'dual':
        return {
          cues: subtitleCues,
          activeCueIndex,
          displayMode: 'word-segmented-translation' as DisplayMode,
          clickable: true,
          translationMap: nativeCues.length ? dualTranslationMap : llmNativeMap,
        };
      case 'target':
      default:
        return {
          cues: subtitleCues,
          activeCueIndex,
          displayMode: 'word-segmented' as DisplayMode,
          clickable: true,
          translationMap: undefined,
        };
    }
  }, [
    subtitleMode,
    subtitleCues,
    nativeCues,
    activeCueIndex,
    nativeActiveIndex,
    dualTranslationMap,
    llmNativeMap,
  ]);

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
          onPlayPause={shortcutCallbacks.onPlayPause}
          onPrevSub={shortcutCallbacks.onPreviousSubtitle}
          onNextSub={shortcutCallbacks.onNextSubtitle}
          abLoopStatus={abLoop.status}
          abLoopATime={abLoop.aTime}
          abLoopBTime={abLoop.bTime}
          onABLoopAdvance={advanceABLoop}
          playbackRate={playbackRate.currentRate}
          onCycleSpeed={cycleSpeed}
          subscreen={popoverSubscreen}
          onSubscreenChange={setPopoverSubscreen}
          learningStep={learning.step}
          passCount={learning.passCount}
          passTarget={learning.passTarget}
          lines={learning.lines}
          targetCues={subtitleCues}
          onSetStep={handleSetStep}
          onAdjustPass={handleAdjustPass}
          onSeekToCue={handleSeekToCue}
        />
      )}
    </AnimatePresence>
  );

  const renderPlayer = () => {
    if (surface === 'popover') return null;
    return (
      <div
        style={{ ...styles.playerContainer, opacity: overlayOpacity }}
        data-testid="player-page"
      >
        {renderOsd()}

        <PlayerSurface
          surface={surface}
          isClickThrough={isClickThrough}
          isPlaying={isPlaying}
          onPlayPause={shortcutCallbacks.onPlayPause}
          playbackRate={playbackRate.currentRate}
          onCycleSpeed={cycleSpeed}
          subtitleContent={
            subtitleRender && subtitleRender.cues.length > 0 ? (
              <SubtitleRenderer
                cues={subtitleRender.cues}
                activeCueIndex={subtitleRender.activeCueIndex}
                currentTime={currentTime}
                displayMode={subtitleRender.displayMode}
                onWordClick={subtitleRender.clickable ? handleWordClick : undefined}
                translationMap={subtitleRender.translationMap}
                variant={surface === 'subtitle-bar' ? 'bar' : 'overlay'}
              />
            ) : undefined
          }
        >
          <div style={styles.playerWrapper}>
            <VideoPlayer ref={playerRef} src={videoSrc} />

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

            {currentVideo && (
              <div style={styles.learningReadout} data-testid="learning-readout">
                Step {learning.step}{' '}
                <span style={styles.learningReadoutNum}>
                  · {learning.passCount}/{learning.passTarget}
                </span>
                {drillMode && <span style={styles.learningReadoutDrill}> · Drill</span>}
              </div>
            )}

            <div style={styles.subtitleModeIndicator} data-testid="subtitle-mode-indicator">
              {SUBTITLE_MODE_LABEL[subtitleMode]}
            </div>

            <div style={styles.playbackRateIndicator} data-testid="playback-rate-indicator">
              {playbackRate.currentRate}x
            </div>
          </div>
        </PlayerSurface>

        {(analysis.analysisResponse || analysis.isLoading || analysis.error) && (
          <AnalysisCard
            response={analysis.analysisResponse}
            isLoading={analysis.isLoading}
            error={analysis.error}
            onClose={analysis.closeAnalysis}
            onRetry={analysis.retry}
          />
        )}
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
      // Apply a Needs-work jump that was requested from the popover.
      if (pendingSeekRef.current != null) {
        const applyPending = () => {
          if (pendingSeekRef.current != null) {
            video.currentTime = pendingSeekRef.current;
            pendingSeekRef.current = null;
            void video.play().catch(() => {});
          }
        };
        if (video.readyState >= 1) {
          applyPending();
        } else {
          video.addEventListener('loadedmetadata', applyPending, { once: true });
        }
      }
    }
  }, [surface, videoSrc]);

  // Step-5 Pass auto-increment (ADR-0001): a whole-clip Pass counts only when
  // the playhead reaches the clip end after a *substantially continuous* Step-5
  // play-through (≥90% of cues elapsed, no large forward seek) — never on a bare
  // skip-to-the-end. Declared here, after the element-binding effect above, so
  // it subscribes to the freshly-bound <video> on the same commit. Manual +/-
  // correction lives in the 100LS controls.
  usePassTracking({
    videoRef: videoElementRef,
    cues: subtitleCues,
    enabled: surface !== 'popover' && learning.step === 5,
    onPass: () => {
      const id = currentVideoIdRef.current;
      if (id != null) learning.incrementPass(id);
    },
  });

  return (
    <div style={styles.appRoot} data-testid="app-root">
      {surface === 'popover' ? renderPopoverLayer() : renderPlayer()}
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
  // Minimal 100LS readout for the mini surface: current Step + Pass progress.
  learningReadout: {
    position: 'absolute',
    top: '12px',
    left: '12px',
    padding: '4px 12px',
    backgroundColor: 'var(--overlay)',
    color: 'var(--text-secondary)',
    borderRadius: 'var(--radius-pill)',
    fontSize: 'var(--font-size-sm)',
    fontWeight: 500,
  },
  learningReadoutNum: {
    fontFamily: 'var(--font-mono)',
  },
  // Drill mode is the one moment this readout lights Iris — it's a transient
  // working state, and no live subtitle word competes for the accent here.
  learningReadoutDrill: {
    color: 'var(--accent)',
  },
  // Subtitle mode (Off/Native/Target/Dual) — a quiet caption pill, centered
  // bottom, so the learner always knows which track is showing.
  subtitleModeIndicator: {
    position: 'absolute',
    bottom: '80px',
    left: '50%',
    transform: 'translateX(-50%)',
    padding: '4px 12px',
    backgroundColor: 'var(--overlay)',
    color: 'var(--text-secondary)',
    borderRadius: 'var(--radius-pill)',
    fontSize: 'var(--font-size-sm)',
    fontWeight: 500,
  },
};

export default App;
