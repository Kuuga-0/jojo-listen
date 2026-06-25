import { describe, it, expect, vi, beforeEach } from 'vitest';
import { renderHook, act, waitFor } from '@testing-library/react';
import { useLearningState } from '../useLearningState';

const mockInvoke = vi.fn();
vi.mock('@tauri-apps/api/core', () => ({
  invoke: (...args: unknown[]) => mockInvoke(...args),
}));

beforeEach(() => {
  mockInvoke.mockReset();
});

describe('useLearningState', () => {
  it('seeds step/pass from a Clip row and loads line progress', async () => {
    mockInvoke.mockResolvedValueOnce([
      { cue_index: 2, drill_count: 4, needs_work: true },
      { cue_index: 5, drill_count: 0, needs_work: true },
    ]);

    const { result } = renderHook(() => useLearningState());

    await act(async () => {
      await result.current.load(1, { currentStep: 5, passCount: 7, passTarget: 100 });
    });

    expect(result.current.step).toBe(5);
    expect(result.current.passCount).toBe(7);
    expect(result.current.passTarget).toBe(100);
    expect(result.current.lines.get(2)).toEqual({ drillCount: 4, needsWork: true });
    expect(mockInvoke).toHaveBeenCalledWith('get_line_progress', { videoId: 1 });
  });

  it('clamps step to 1..5 and persists', () => {
    mockInvoke.mockResolvedValue(undefined);
    const { result } = renderHook(() => useLearningState());

    act(() => result.current.setStep(1, 9));
    expect(result.current.step).toBe(5);
    expect(mockInvoke).toHaveBeenCalledWith('set_clip_step', { videoId: 1, step: 5 });

    act(() => result.current.setStep(1, 0));
    expect(result.current.step).toBe(1);
  });

  it('increments a pass from the backend-returned value', async () => {
    mockInvoke.mockResolvedValueOnce(1);
    const { result } = renderHook(() => useLearningState());

    await act(async () => {
      await result.current.incrementPass(1);
    });
    expect(result.current.passCount).toBe(1);
    expect(mockInvoke).toHaveBeenCalledWith('increment_pass', { videoId: 1 });
  });

  it('adjustPass never goes below zero', () => {
    mockInvoke.mockResolvedValue(undefined);
    const { result } = renderHook(() => useLearningState());

    act(() => result.current.adjustPass(1, -3));
    expect(result.current.passCount).toBe(0);
    expect(mockInvoke).toHaveBeenCalledWith('set_pass_count', { videoId: 1, passCount: 0 });
  });

  it('increments a line drill count optimistically', async () => {
    mockInvoke.mockResolvedValueOnce(3);
    const { result } = renderHook(() => useLearningState());

    await act(async () => {
      await result.current.incrementDrill(1, 4);
    });
    expect(result.current.lines.get(4)?.drillCount).toBe(3);
    expect(mockInvoke).toHaveBeenCalledWith('increment_drill', { videoId: 1, cueIndex: 4 });
  });

  it('toggles needs-work and persists the new value', async () => {
    mockInvoke.mockResolvedValue(undefined);
    const { result } = renderHook(() => useLearningState());

    act(() => result.current.toggleNeedsWork(1, 2));
    await waitFor(() => expect(result.current.lines.get(2)?.needsWork).toBe(true));
    expect(mockInvoke).toHaveBeenCalledWith('set_needs_work', {
      videoId: 1,
      cueIndex: 2,
      needsWork: true,
    });

    act(() => result.current.toggleNeedsWork(1, 2));
    await waitFor(() => expect(result.current.lines.get(2)?.needsWork).toBe(false));
  });
});
