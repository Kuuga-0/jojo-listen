import { describe, it, expect, vi } from 'vitest';
import { render, screen, fireEvent } from '@testing-library/react';
import { NowPlayingStrip } from '../NowPlayingStrip';
import type { ABLoopStatus } from '../../hooks/useABLoop';

vi.mock('motion/react', () => ({
  useReducedMotion: () => false,
}));

const baseProps = {
  videoTitle: 'test.mp4',
  currentTime: 30,
  duration: 120,
  isPlaying: false,
  onPlayPause: vi.fn(),
  onPrevSub: vi.fn(),
  onNextSub: vi.fn(),
  abLoopStatus: 'idle' as ABLoopStatus,
  abLoopATime: null,
  abLoopBTime: null,
  onABLoopAdvance: vi.fn(),
  playbackRate: 1.0 as const,
  onCycleSpeed: vi.fn(),
  surface: 'mini' as const,
  onSwitchSurface: vi.fn(),
};

describe('NowPlayingStrip', () => {
  it('renders title and mono timestamps', () => {
    render(<NowPlayingStrip {...baseProps} />);
    expect(screen.getByTestId('now-playing-title')).toHaveTextContent('test.mp4');
    expect(screen.getByTestId('now-playing-strip')).toHaveTextContent('00:30 / 02:00');
  });

  it('swaps Play to Pause glyph when isPlaying flips', () => {
    const { rerender } = render(<NowPlayingStrip {...baseProps} isPlaying={false} />);
    expect(screen.getByTestId('now-playing-play-pause')).toHaveAttribute(
      'aria-label',
      'Play',
    );
    rerender(<NowPlayingStrip {...baseProps} isPlaying={true} />);
    expect(screen.getByTestId('now-playing-play-pause')).toHaveAttribute(
      'aria-label',
      'Pause',
    );
  });

  it('renders A-B pill label for each loop state', () => {
    const { rerender } = render(<NowPlayingStrip {...baseProps} abLoopStatus="idle" />);
    expect(screen.getByTestId('now-playing-ab-pill')).toHaveTextContent('Set A');

    rerender(
      <NowPlayingStrip
        {...baseProps}
        abLoopStatus="a_set"
        abLoopATime={201}
      />,
    );
    expect(screen.getByTestId('now-playing-ab-pill')).toHaveTextContent('A 03:21 · Set B');

    rerender(
      <NowPlayingStrip
        {...baseProps}
        abLoopStatus="ab_set"
        abLoopATime={201}
        abLoopBTime={348}
      />,
    );
    expect(screen.getByTestId('now-playing-ab-pill')).toHaveTextContent(
      'Loop A 03:21 → B 05:48',
    );

    rerender(
      <NowPlayingStrip
        {...baseProps}
        abLoopStatus="looping"
        abLoopATime={201}
        abLoopBTime={348}
      />,
    );
    expect(screen.getByTestId('now-playing-ab-pill')).toHaveTextContent(
      'Loop A 03:21 → B 05:48',
    );
  });

  it('renders the speed pill with mono x suffix', () => {
    render(<NowPlayingStrip {...baseProps} playbackRate={1.25} />);
    expect(screen.getByTestId('now-playing-speed-pill')).toHaveTextContent('1.25x');
  });

  it('marks the current surface chip as active', () => {
    const { rerender } = render(<NowPlayingStrip {...baseProps} surface="mini" />);
    const miniChip = screen.getByTestId('now-playing-chip-mini');
    const barChip = screen.getByTestId('now-playing-chip-bar');
    // jsdom does not resolve `var(...)` against a stylesheet, so we read the
    // raw inline-style attribute instead of relying on `toHaveStyle`.
    expect(miniChip.getAttribute('style')).toContain('var(--accent)');
    expect(barChip.getAttribute('style')).not.toContain('var(--accent)');

    rerender(<NowPlayingStrip {...baseProps} surface="subtitle-bar" />);
    expect(
      screen.getByTestId('now-playing-chip-bar').getAttribute('style'),
    ).toContain('var(--accent)');
  });

  it('calls handlers when interactive elements are clicked', () => {
    const onPlayPause = vi.fn();
    const onPrevSub = vi.fn();
    const onNextSub = vi.fn();
    const onCycleSpeed = vi.fn();
    const onSwitchSurface = vi.fn();
    const onABLoopAdvance = vi.fn();
    render(
      <NowPlayingStrip
        {...baseProps}
        onPlayPause={onPlayPause}
        onPrevSub={onPrevSub}
        onNextSub={onNextSub}
        onCycleSpeed={onCycleSpeed}
        onSwitchSurface={onSwitchSurface}
        onABLoopAdvance={onABLoopAdvance}
      />,
    );
    fireEvent.click(screen.getByTestId('now-playing-play-pause'));
    fireEvent.click(screen.getByTestId('now-playing-prev-sub'));
    fireEvent.click(screen.getByTestId('now-playing-next-sub'));
    fireEvent.click(screen.getByTestId('now-playing-speed-pill'));
    fireEvent.click(screen.getByTestId('now-playing-chip-bar'));
    fireEvent.click(screen.getByTestId('now-playing-ab-pill'));
    expect(onPlayPause).toHaveBeenCalled();
    expect(onPrevSub).toHaveBeenCalled();
    expect(onNextSub).toHaveBeenCalled();
    expect(onCycleSpeed).toHaveBeenCalled();
    expect(onSwitchSurface).toHaveBeenCalledWith('subtitle-bar');
    expect(onABLoopAdvance).toHaveBeenCalled();
  });
});
