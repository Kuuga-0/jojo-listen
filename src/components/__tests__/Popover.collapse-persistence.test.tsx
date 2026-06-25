import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import { Popover } from '../Popover';
import type { VideoInfo } from '../../hooks/useProgress';

// AC5: collapse-toggle persists across popover open/close cycles
// AND across app restarts.
//
// "App restart" is simulated by:
// 1. Mounting the Popover with collapse=false in storage.
// 2. Clicking the collapse toggle so the setting becomes 'true'.
// 3. Unmounting (== popover close).
// 4. Remounting with a fresh mock where get_setting returns 'true' (== restart).
// 5. Asserting the collapsed-hint line renders and the strip does not.

const mockInvoke = vi.fn();
const settingsStore = new Map<string, string>();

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

function makeVideo(): VideoInfo {
  return {
    id: 1,
    fileName: 'persist-me.mp4',
    filePath: '/tmp/persist-me.mp4',
    watchCount: 0,
    lastWatchedAt: null,
    progressPercent: 0,
    currentStep: 1,
    passCount: 0,
    passTarget: 100,
    needsWorkCount: 0,
  };
}

const baseProps = {
  currentVideo: makeVideo(),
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

function invokeImpl(cmd: string, args?: { key?: string; value?: string }) {
  if (cmd === 'get_setting') {
    if (!args?.key) return Promise.resolve(null);
    return Promise.resolve(settingsStore.get(args.key) ?? null);
  }
  if (cmd === 'set_setting') {
    if (args?.key !== undefined && args?.value !== undefined) {
      settingsStore.set(args.key, args.value);
    }
    return Promise.resolve(undefined);
  }
  if (cmd === 'is_first_launch') return Promise.resolve(false);
  if (cmd === 'mark_onboarding_shown') return Promise.resolve(undefined);
  if (cmd === 'get_global_shortcuts_enabled') return Promise.resolve(true);
  return Promise.resolve(undefined);
}

describe('Popover collapse persistence (AC5)', () => {
  beforeEach(() => {
    settingsStore.clear();
    vi.clearAllMocks();
    mockInvoke.mockImplementation(
      (cmd: string, args?: { key?: string; value?: string }) => invokeImpl(cmd, args),
    );
  });

  it('persists collapse toggle across an open/close (unmount/remount) cycle', async () => {
    const { unmount } = render(<Popover {...baseProps} />);

    // Initially expanded: strip visible, no collapsed hint.
    await waitFor(() => {
      expect(screen.getByTestId('now-playing-strip')).toBeInTheDocument();
    });
    expect(screen.queryByTestId('popover-collapsed-hint')).not.toBeInTheDocument();

    // Click collapse toggle.
    fireEvent.click(screen.getByTestId('popover-collapse-toggle'));

    await waitFor(() => {
      expect(mockInvoke).toHaveBeenCalledWith('set_setting', {
        key: 'popover_now_playing_collapsed',
        value: 'true',
      });
    });

    // Setting is now persisted in our fake store.
    expect(settingsStore.get('popover_now_playing_collapsed')).toBe('true');

    // Unmount == popover closed.
    unmount();

    // Remount == popover reopened. Settings store is intact.
    render(<Popover {...baseProps} />);

    // Collapsed hint should now render, strip should not.
    await waitFor(() => {
      expect(screen.getByTestId('popover-collapsed-hint')).toBeInTheDocument();
    });
    expect(screen.queryByTestId('now-playing-strip')).not.toBeInTheDocument();
  });

  it('restores collapsed state on a simulated app restart', async () => {
    // Simulate prior session having persisted 'true'.
    settingsStore.set('popover_now_playing_collapsed', 'true');

    render(<Popover {...baseProps} />);

    // First effect reads the setting; the collapsed hint should appear.
    await waitFor(() => {
      expect(screen.getByTestId('popover-collapsed-hint')).toBeInTheDocument();
    });
    expect(screen.queryByTestId('now-playing-strip')).not.toBeInTheDocument();
  });

  it('round-trips collapsed -> expanded persistence', async () => {
    settingsStore.set('popover_now_playing_collapsed', 'true');

    const { unmount } = render(<Popover {...baseProps} />);
    await waitFor(() => {
      expect(screen.getByTestId('popover-collapsed-hint')).toBeInTheDocument();
    });

    // Toggle back to expanded.
    fireEvent.click(screen.getByTestId('popover-collapse-toggle'));
    await waitFor(() => {
      expect(mockInvoke).toHaveBeenCalledWith('set_setting', {
        key: 'popover_now_playing_collapsed',
        value: 'false',
      });
    });

    unmount();

    render(<Popover {...baseProps} />);
    await waitFor(() => {
      expect(screen.getByTestId('now-playing-strip')).toBeInTheDocument();
    });
    expect(screen.queryByTestId('popover-collapsed-hint')).not.toBeInTheDocument();
  });
});
