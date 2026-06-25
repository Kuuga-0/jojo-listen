import { useState, useCallback } from 'react';
import { invoke } from '@tauri-apps/api/core';

/**
 * The 100LS learning state for the current Clip: the advisory Step marker, the
 * whole-clip Pass counter (toward the "100"), and per-line Drill / Needs-work
 * state. Backed by the Rust `videos` + `line_progress` tables; this hook keeps
 * an optimistic local mirror so the UI updates instantly.
 */

/** Per-line state keyed by 0-based cue index within the Target track. */
export interface LineState {
  drillCount: number;
  needsWork: boolean;
}

/** Shape returned by the Rust `get_line_progress` command (snake_case). */
interface RawLineProgress {
  cue_index: number;
  drill_count: number;
  needs_work: boolean;
}

/** Subset of a Clip's row used to seed learning state. */
export interface ClipLearningSeed {
  currentStep?: number;
  passCount?: number;
  passTarget?: number;
}

export interface UseLearningStateReturn {
  /** Current advisory Step (1..5). */
  step: number;
  passCount: number;
  passTarget: number;
  /** Per-cue-index line state (drill count + needs-work). */
  lines: Map<number, LineState>;

  /** Seed step/pass from a loaded Clip row, then fetch line progress. */
  load: (videoId: number, seed?: ClipLearningSeed) => Promise<void>;

  setStep: (videoId: number, step: number) => void;
  /** Auto-increment a whole-clip Pass (Step-5 clip-end). Returns the new count. */
  incrementPass: (videoId: number) => Promise<number>;
  /** Manual +/- correction of the Pass count. */
  adjustPass: (videoId: number, delta: number) => void;
  setPassTarget: (videoId: number, target: number) => void;

  /** Record one Step-4 loop of a line. Returns the new drill count. */
  incrementDrill: (videoId: number, cueIndex: number) => Promise<number>;
  toggleNeedsWork: (videoId: number, cueIndex: number) => void;
}

const clampStep = (s: number) => Math.min(5, Math.max(1, Math.round(s)));

export function useLearningState(): UseLearningStateReturn {
  const [step, setStepState] = useState(1);
  const [passCount, setPassCount] = useState(0);
  const [passTarget, setPassTarget] = useState(100);
  const [lines, setLines] = useState<Map<number, LineState>>(new Map());

  const load = useCallback(async (videoId: number, seed?: ClipLearningSeed) => {
    if (seed) {
      if (seed.currentStep != null) setStepState(clampStep(seed.currentStep));
      if (seed.passCount != null) setPassCount(Math.max(0, seed.passCount));
      if (seed.passTarget != null) setPassTarget(Math.max(1, seed.passTarget));
    }
    try {
      const rows = await invoke<RawLineProgress[]>('get_line_progress', { videoId });
      const map = new Map<number, LineState>();
      for (const r of rows) {
        map.set(r.cue_index, { drillCount: r.drill_count, needsWork: r.needs_work });
      }
      setLines(map);
    } catch (error) {
      console.error('Failed to load line progress:', error);
    }
  }, []);

  const setStep = useCallback((videoId: number, next: number) => {
    const clamped = clampStep(next);
    setStepState(clamped);
    invoke('set_clip_step', { videoId, step: clamped }).catch((error) => {
      console.error('Failed to set clip step:', error);
    });
  }, []);

  const incrementPass = useCallback(async (videoId: number): Promise<number> => {
    try {
      const next = await invoke<number>('increment_pass', { videoId });
      setPassCount(next);
      return next;
    } catch (error) {
      console.error('Failed to increment pass:', error);
      return passCount;
    }
  }, [passCount]);

  const adjustPass = useCallback((videoId: number, delta: number) => {
    setPassCount((prev) => {
      const next = Math.max(0, prev + delta);
      invoke('set_pass_count', { videoId, passCount: next }).catch((error) => {
        console.error('Failed to adjust pass count:', error);
      });
      return next;
    });
  }, []);

  const setPassTargetCb = useCallback((videoId: number, target: number) => {
    const next = Math.max(1, Math.round(target));
    setPassTarget(next);
    invoke('set_pass_target', { videoId, passTarget: next }).catch((error) => {
      console.error('Failed to set pass target:', error);
    });
  }, []);

  const incrementDrill = useCallback(
    async (videoId: number, cueIndex: number): Promise<number> => {
      try {
        const next = await invoke<number>('increment_drill', { videoId, cueIndex });
        setLines((prev) => {
          const map = new Map(prev);
          const cur = map.get(cueIndex) ?? { drillCount: 0, needsWork: false };
          map.set(cueIndex, { ...cur, drillCount: next });
          return map;
        });
        return next;
      } catch (error) {
        console.error('Failed to increment drill:', error);
        return lines.get(cueIndex)?.drillCount ?? 0;
      }
    },
    [lines],
  );

  const toggleNeedsWork = useCallback((videoId: number, cueIndex: number) => {
    setLines((prev) => {
      const map = new Map(prev);
      const cur = map.get(cueIndex) ?? { drillCount: 0, needsWork: false };
      const next = !cur.needsWork;
      map.set(cueIndex, { ...cur, needsWork: next });
      invoke('set_needs_work', { videoId, cueIndex, needsWork: next }).catch((error) => {
        console.error('Failed to set needs-work:', error);
      });
      return map;
    });
  }, []);

  return {
    step,
    passCount,
    passTarget,
    lines,
    load,
    setStep,
    incrementPass,
    adjustPass,
    setPassTarget: setPassTargetCb,
    incrementDrill,
    toggleNeedsWork,
  };
}
