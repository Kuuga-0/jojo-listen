import { useEffect, useRef } from 'react';
import type { SubtitleCue } from '../lib/subtitle/types';

/**
 * Step-5 Pass auto-increment trigger (ADR-0001).
 *
 * A whole-clip Pass counts **only** when the playhead reaches the clip end
 * after a *substantially continuous* play-through — not on the bare `ended`
 * event, which would also reward a skip-to-the-end. "Substantially continuous"
 * is, per the ADR:
 *   - **≥90% of the Target cues elapsed** (the primary guard — skipping a
 *     chunk forward leaves cues unseen, so coverage drops below the bar), and
 *   - **no large forward seek** (a secondary taint that additionally rejects
 *     the case where the learner had already seen ≥90% and then jumped past
 *     the tail just to fire `ended`).
 *
 * The caller enables tracking only while the Clip is on Step 5 and a player
 * surface is live; toggling `enabled` (or loading a new clip) starts a fresh
 * play-through. Manual +/- correction of the Pass count lives elsewhere.
 *
 * NOTE: must be called *after* the effect that binds `videoRef.current` to the
 * live `<video>` element, so its subscribe effect reads the freshly-bound
 * element on the same commit (effects run in call order).
 */

/** A forward jump larger than this (seconds) disqualifies the play-through. */
export const LARGE_FORWARD_SEEK_SECONDS = 10;
/** Fraction of the Target cues that must elapse for the play-through to count. */
export const MIN_CUE_COVERAGE = 0.9;

export interface UsePassTrackingOptions {
  videoRef: React.RefObject<HTMLVideoElement | null>;
  /** The Target-track cues — the coverage denominator. */
  cues: SubtitleCue[];
  /** Track only while the Clip is on Step 5 and a player surface is live. */
  enabled: boolean;
  /** Called once when a qualifying play-through reaches the clip end. */
  onPass: () => void;
}

export function usePassTracking({
  videoRef,
  cues,
  enabled,
  onPass,
}: UsePassTrackingOptions): void {
  const seenCuesRef = useRef<Set<number>>(new Set());
  const taintedRef = useRef(false);
  const lastTimeRef = useRef(0);
  const onPassRef = useRef(onPass);
  onPassRef.current = onPass;

  useEffect(() => {
    const video = videoRef.current;
    if (!video || !enabled) return;

    // A fresh play-through begins whenever tracking (re-)engages: entering
    // Step 5, opening a player surface, or loading a different Clip.
    seenCuesRef.current = new Set();
    taintedRef.current = false;
    lastTimeRef.current = video.currentTime;

    const findCueIndex = (time: number): number => {
      for (let i = 0; i < cues.length; i++) {
        if (time >= cues[i].startTime && time <= cues[i].endTime) return i;
      }
      return -1;
    };

    const handleTimeUpdate = () => {
      const t = video.currentTime;
      const idx = findCueIndex(t);
      if (idx >= 0) seenCuesRef.current.add(idx);
      lastTimeRef.current = t;
    };

    const handleSeeked = () => {
      const t = video.currentTime;
      if (t <= 1) {
        // Jumping back to the very start opens a new play-through.
        seenCuesRef.current = new Set();
        taintedRef.current = false;
      } else if (t - lastTimeRef.current > LARGE_FORWARD_SEEK_SECONDS) {
        taintedRef.current = true;
      }
      lastTimeRef.current = t;
    };

    const handleEnded = () => {
      const needed = Math.ceil(cues.length * MIN_CUE_COVERAGE);
      const covered = seenCuesRef.current.size >= needed;
      if (!taintedRef.current && covered) {
        onPassRef.current();
      }
      // Whether or not it counted, the next play-through starts clean.
      seenCuesRef.current = new Set();
      taintedRef.current = false;
    };

    video.addEventListener('timeupdate', handleTimeUpdate);
    video.addEventListener('seeked', handleSeeked);
    video.addEventListener('ended', handleEnded);
    return () => {
      video.removeEventListener('timeupdate', handleTimeUpdate);
      video.removeEventListener('seeked', handleSeeked);
      video.removeEventListener('ended', handleEnded);
    };
  }, [videoRef, cues, enabled]);
}
