import { describe, it, expect, vi, afterEach } from 'vitest';
import { renderHook, act } from '@testing-library/react';
import { usePassTracking, LARGE_FORWARD_SEEK_SECONDS } from '../usePassTracking';
import type { SubtitleCue } from '../../lib/subtitle/types';

function createMockVideoElement() {
  const listeners: Record<string, EventListener[]> = {};
  const video = {
    currentTime: 0,
    duration: 100,
    paused: true,
    ended: false,
    addEventListener: vi.fn((event: string, handler: EventListener) => {
      (listeners[event] ??= []).push(handler);
    }),
    removeEventListener: vi.fn((event: string, handler: EventListener) => {
      listeners[event] = (listeners[event] ?? []).filter((h) => h !== handler);
    }),
  } as unknown as HTMLVideoElement;
  const fire = (event: string) =>
    act(() => {
      for (const h of listeners[event] ?? []) h(new Event(event));
    });
  const setTime = (t: number) => {
    (video as { currentTime: number }).currentTime = t;
  };
  return { video, fire, setTime };
}

/** Ten 1s cues at 0–1, 2–3, ... 18–19. */
function makeCues(n = 10): SubtitleCue[] {
  return Array.from({ length: n }, (_, i) => ({
    id: String(i),
    startTime: i * 2,
    endTime: i * 2 + 1,
    text: `line ${i}`,
    originalText: `line ${i}`,
  }));
}

describe('usePassTracking (ADR-0001 continuity guard)', () => {
  afterEach(() => vi.restoreAllMocks());

  /** Play through the first `count` cues (sets playhead to each cue midpoint). */
  function playThrough(
    h: ReturnType<typeof createMockVideoElement>,
    cues: SubtitleCue[],
    count: number,
  ) {
    for (let i = 0; i < count; i++) {
      h.setTime(cues[i].startTime + 0.5);
      h.fire('timeupdate');
    }
  }

  it('counts a Pass on a continuous full play-through', () => {
    const h = createMockVideoElement();
    const onPass = vi.fn();
    const cues = makeCues(10);
    renderHook(() =>
      usePassTracking({ videoRef: { current: h.video }, cues, enabled: true, onPass }),
    );

    playThrough(h, cues, 10);
    h.fire('ended');

    expect(onPass).toHaveBeenCalledTimes(1);
  });

  it('counts when coverage is exactly 90%', () => {
    const h = createMockVideoElement();
    const onPass = vi.fn();
    const cues = makeCues(10);
    renderHook(() =>
      usePassTracking({ videoRef: { current: h.video }, cues, enabled: true, onPass }),
    );

    playThrough(h, cues, 9); // 9/10 = 0.9
    h.fire('ended');

    expect(onPass).toHaveBeenCalledTimes(1);
  });

  it('does NOT count when coverage is below 90% (skipped a chunk)', () => {
    const h = createMockVideoElement();
    const onPass = vi.fn();
    const cues = makeCues(10);
    renderHook(() =>
      usePassTracking({ videoRef: { current: h.video }, cues, enabled: true, onPass }),
    );

    playThrough(h, cues, 5); // only half the cues seen
    h.fire('ended');

    expect(onPass).not.toHaveBeenCalled();
  });

  it('does NOT count when a large forward seek taints the play-through', () => {
    const h = createMockVideoElement();
    const onPass = vi.fn();
    const cues = makeCues(10);
    renderHook(() =>
      usePassTracking({ videoRef: { current: h.video }, cues, enabled: true, onPass }),
    );

    playThrough(h, cues, 9); // coverage met...
    // ...but then jump far forward (from the last playhead position) past the
    // tail to force the end.
    const lastPlayed = cues[8].startTime + 0.5;
    h.setTime(lastPlayed + LARGE_FORWARD_SEEK_SECONDS + 5);
    h.fire('seeked');
    h.fire('ended');

    expect(onPass).not.toHaveBeenCalled();
  });

  it('tolerates a small forward seek (≤ threshold)', () => {
    const h = createMockVideoElement();
    const onPass = vi.fn();
    const cues = makeCues(10);
    renderHook(() =>
      usePassTracking({ videoRef: { current: h.video }, cues, enabled: true, onPass }),
    );

    // Nudge forward 5s a couple of times while covering the cues — normal use.
    for (let i = 0; i < 10; i++) {
      h.setTime(cues[i].startTime + 0.5);
      h.fire('timeupdate');
      h.setTime(cues[i].startTime + 0.5 + 5); // +5s nudge, under the 10s bar
      h.fire('seeked');
    }
    h.fire('ended');

    expect(onPass).toHaveBeenCalledTimes(1);
  });

  it('does NOT count while disabled (Step ≠ 5)', () => {
    const h = createMockVideoElement();
    const onPass = vi.fn();
    const cues = makeCues(10);
    renderHook(() =>
      usePassTracking({ videoRef: { current: h.video }, cues, enabled: false, onPass }),
    );

    playThrough(h, cues, 10);
    h.fire('ended');

    expect(onPass).not.toHaveBeenCalled();
  });

  it('starts a fresh play-through after each end', () => {
    const h = createMockVideoElement();
    const onPass = vi.fn();
    const cues = makeCues(10);
    renderHook(() =>
      usePassTracking({ videoRef: { current: h.video }, cues, enabled: true, onPass }),
    );

    playThrough(h, cues, 10);
    h.fire('ended'); // Pass #1

    // Second play-through only covers half → must not count.
    playThrough(h, cues, 4);
    h.fire('ended');

    expect(onPass).toHaveBeenCalledTimes(1);
  });

  it('seeking back to the start resets a tainted play-through', () => {
    const h = createMockVideoElement();
    const onPass = vi.fn();
    const cues = makeCues(10);
    renderHook(() =>
      usePassTracking({ videoRef: { current: h.video }, cues, enabled: true, onPass }),
    );

    // Taint, then rewind to the start and watch cleanly through.
    h.setTime(50);
    h.fire('seeked'); // large forward from 0 → tainted
    h.setTime(0);
    h.fire('seeked'); // back to start → fresh play-through
    playThrough(h, cues, 10);
    h.fire('ended');

    expect(onPass).toHaveBeenCalledTimes(1);
  });
});
