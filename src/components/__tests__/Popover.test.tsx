import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import { Popover } from '../Popover';
import type { VideoInfo } from '../../hooks/useProgress';

const mockInvoke = vi.fn();

vi.mock('@tauri-apps/api/core', () => ({
  invoke: (...args: unknown[]) => mockInvoke(...args),
}));

vi.mock('tauri-plugin-keychain', () => ({
  getItem: vi.fn().mockResolvedValue(null),
  saveItem: vi.fn().mockResolvedValue(undefined),
  removeItem: vi.fn().mockResolvedValue(undefined),
}));

vi.mock('motion/react', async () => {
  const React = await import('react');
  return {
    motion: new Proxy(
      {},
      {
        get:
          (_target, key: string) =>
          ({ children, ...props }: { children?: React.ReactNode } & Record<string, unknown>) =>
            React.createElement(key, props as Record<string, unknown>, children),
      },
    ),
    AnimatePresence: ({ children }: { children?: React.ReactNode }) => children,
    useReducedMotion: () => false,
  };
});

function makeVideo(overrides: Partial<VideoInfo> = {}): VideoInfo {
  return {
    id: 1,
    fileName: 'test.mp4',
    filePath: '/tmp/test.mp4',
    watchCount: 0,
    lastWatchedAt: null,
    progressPercent: 0,
    currentStep: 1,
    passCount: 0,
    passTarget: 100,
    needsWorkCount: 0,
    ...overrides,
  };
}

const baseProps = {
  currentVideo: null,
  videoList: [] as VideoInfo[],
  surface: 'mini' as const,
  isPlaying: false,
  currentTime: 0,
  duration: 0,
  onImportVideo: vi.fn(),
  onVideoSelect: vi.fn(),
  onLaunchSurface: vi.fn(),
  onPlayPause: vi.fn(),
  onPrevSub: vi.fn(),
  onNextSub: vi.fn(),
  abLoopStatus: 'idle' as const,
  abLoopATime: null,
  abLoopBTime: null,
  onABLoopAdvance: vi.fn(),
  playbackRate: 1.0 as const,
  onCycleSpeed: vi.fn(),
};

function defaultInvokeImpl(cmd: string): Promise<unknown> {
  if (cmd === 'get_setting') return Promise.resolve(null);
  if (cmd === 'set_setting') return Promise.resolve(undefined);
  if (cmd === 'is_first_launch') return Promise.resolve(false);
  if (cmd === 'mark_onboarding_shown') return Promise.resolve(undefined);
  if (cmd === 'get_global_shortcuts_enabled') return Promise.resolve(true);
  return Promise.resolve(undefined);
}

describe('Popover', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockInvoke.mockImplementation((cmd: string) => defaultInvokeImpl(cmd));
  });

  it('renders idle layout with empty state when no videos exist', async () => {
    render(<Popover {...baseProps} />);
    expect(screen.getByTestId('popover-root')).toBeInTheDocument();
    expect(screen.getByText('JoJo Listen')).toBeInTheDocument();
    expect(screen.getByText('Library')).toBeInTheDocument();
    await waitFor(() => {
      expect(screen.getByTestId('popover-empty-state')).toHaveTextContent(
        'No videos yet. Import to start.',
      );
    });
  });

  it('renders library rows with metadata', () => {
    const videos = [
      makeVideo({ id: 1, fileName: 'one.mp4', watchCount: 3, progressPercent: 42 }),
      makeVideo({ id: 2, fileName: 'two.mp4', watchCount: 12, progressPercent: 88 }),
    ];
    render(<Popover {...baseProps} videoList={videos} />);
    expect(screen.getByTestId('popover-library-row-1')).toHaveTextContent('one.mp4');
    expect(screen.getByTestId('popover-library-row-1')).toHaveTextContent('3 · 42%');
    expect(screen.getByTestId('popover-library-row-2')).toHaveTextContent('12 · 88%');
  });

  it('invokes onVideoSelect when a library row is clicked', () => {
    const onVideoSelect = vi.fn();
    const video = makeVideo({ id: 7, fileName: 'pick.mp4' });
    render(<Popover {...baseProps} videoList={[video]} onVideoSelect={onVideoSelect} />);
    fireEvent.click(screen.getByTestId('popover-library-row-7'));
    expect(onVideoSelect).toHaveBeenCalledWith(video);
  });

  it('disables mini/subtitle-bar launchers when no video is loaded', () => {
    render(<Popover {...baseProps} />);
    expect(screen.getByTestId('popover-launch-mini')).toBeDisabled();
    expect(screen.getByTestId('popover-launch-bar')).toBeDisabled();
  });

  it('enables mini/subtitle-bar launchers when a video is loaded', () => {
    const video = makeVideo();
    render(<Popover {...baseProps} currentVideo={video} />);
    expect(screen.getByTestId('popover-launch-mini')).not.toBeDisabled();
    expect(screen.getByTestId('popover-launch-bar')).not.toBeDisabled();
  });

  it('invokes onImportVideo from the import button', () => {
    const onImportVideo = vi.fn();
    render(<Popover {...baseProps} onImportVideo={onImportVideo} />);
    fireEvent.click(screen.getByTestId('popover-import-button'));
    expect(onImportVideo).toHaveBeenCalled();
  });

  it('shows the now-playing strip when a video is loaded and not collapsed', async () => {
    const video = makeVideo();
    render(<Popover {...baseProps} currentVideo={video} />);
    await waitFor(() => {
      expect(screen.getByTestId('now-playing-strip')).toBeInTheDocument();
    });
  });

  it('does not show the now-playing strip when no video is loaded', () => {
    render(<Popover {...baseProps} />);
    expect(screen.queryByTestId('now-playing-strip')).not.toBeInTheDocument();
  });

  it('persists collapse toggle to the settings table', async () => {
    const video = makeVideo();
    render(<Popover {...baseProps} currentVideo={video} />);
    fireEvent.click(screen.getByTestId('popover-collapse-toggle'));
    await waitFor(() => {
      expect(mockInvoke).toHaveBeenCalledWith('set_setting', {
        key: 'popover_now_playing_collapsed',
        value: 'true',
      });
    });
  });

  it('renders the collapsed hint line when collapse setting is true', async () => {
    mockInvoke.mockImplementation((cmd: string) => {
      if (cmd === 'get_setting') return Promise.resolve('true');
      return defaultInvokeImpl(cmd);
    });
    const video = makeVideo({ fileName: 'collapse-me.mp4' });
    render(<Popover {...baseProps} currentVideo={video} />);
    await waitFor(() => {
      expect(screen.getByTestId('popover-collapsed-hint')).toBeInTheDocument();
    });
    expect(screen.queryByTestId('now-playing-strip')).not.toBeInTheDocument();
  });

  describe('Subscreen navigation', () => {
    it('shows library screen by default and renders settings on gear click', async () => {
      render(<Popover {...baseProps} />);
      expect(screen.getByTestId('popover-library-screen')).toBeInTheDocument();
      expect(screen.queryByTestId('popover-settings-screen')).not.toBeInTheDocument();

      fireEvent.click(screen.getByTestId('popover-settings-button'));

      await waitFor(() => {
        expect(screen.getByTestId('popover-settings-screen')).toBeInTheDocument();
      });
      expect(screen.queryByTestId('popover-library-screen')).not.toBeInTheDocument();
    });

    it('returns to library when settings back button is clicked', async () => {
      render(<Popover {...baseProps} />);
      fireEvent.click(screen.getByTestId('popover-settings-button'));

      await waitFor(() => {
        expect(screen.getByTestId('settings-back-button')).toBeInTheDocument();
      });

      fireEvent.click(screen.getByTestId('settings-back-button'));

      await waitFor(() => {
        expect(screen.getByTestId('popover-library-screen')).toBeInTheDocument();
      });
    });

    it('respects controlled subscreen prop', async () => {
      const onSubscreenChange = vi.fn();
      const { rerender } = render(
        <Popover {...baseProps} subscreen="library" onSubscreenChange={onSubscreenChange} />,
      );
      expect(screen.getByTestId('popover-library-screen')).toBeInTheDocument();

      rerender(
        <Popover {...baseProps} subscreen="settings" onSubscreenChange={onSubscreenChange} />,
      );

      await waitFor(() => {
        expect(screen.getByTestId('popover-settings-screen')).toBeInTheDocument();
      });
    });

    it('notifies parent via onSubscreenChange when navigating', async () => {
      const onSubscreenChange = vi.fn();
      render(<Popover {...baseProps} onSubscreenChange={onSubscreenChange} />);
      fireEvent.click(screen.getByTestId('popover-settings-button'));
      await waitFor(() => {
        expect(onSubscreenChange).toHaveBeenCalledWith('settings');
      });
    });
  });

  describe('Onboarding banner', () => {
    it('renders the onboarding banner on first launch', async () => {
      mockInvoke.mockImplementation((cmd: string) => {
        if (cmd === 'is_first_launch') return Promise.resolve(true);
        return defaultInvokeImpl(cmd);
      });
      render(<Popover {...baseProps} />);
      await waitFor(() => {
        expect(screen.getByTestId('onboarding-banner')).toBeInTheDocument();
      });
    });

    it('does not render the banner when not first launch', async () => {
      mockInvoke.mockImplementation((cmd: string) => {
        if (cmd === 'is_first_launch') return Promise.resolve(false);
        return defaultInvokeImpl(cmd);
      });
      render(<Popover {...baseProps} />);
      await waitFor(() => {
        expect(screen.getByTestId('popover-library-screen')).toBeInTheDocument();
      });
      expect(screen.queryByTestId('onboarding-banner')).not.toBeInTheDocument();
    });

    it('dismisses banner and persists via mark_onboarding_shown', async () => {
      mockInvoke.mockImplementation((cmd: string) => {
        if (cmd === 'is_first_launch') return Promise.resolve(true);
        return defaultInvokeImpl(cmd);
      });
      render(<Popover {...baseProps} />);
      await waitFor(() => {
        expect(screen.getByTestId('onboarding-banner')).toBeInTheDocument();
      });

      fireEvent.click(screen.getByTestId('onboarding-dismiss'));

      await waitFor(() => {
        expect(screen.queryByTestId('onboarding-banner')).not.toBeInTheDocument();
        expect(mockInvoke).toHaveBeenCalledWith('mark_onboarding_shown');
      });
    });
  });
});
