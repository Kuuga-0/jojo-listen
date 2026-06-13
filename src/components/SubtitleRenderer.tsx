import { useMemo, useCallback } from 'react';
import type { SubtitleCue } from '../lib/subtitle/types';
import { segmentWords, type WordSegment } from '../lib/subtitle/segmenter';

export type DisplayMode =
  | 'word-segmented'
  | 'word-segmented-translation'
  | 'plain'
  | 'plain-translation';

/**
 * Layout variant.
 * - `overlay`: floats as an absolute scrim card near the bottom of the mini
 *   surface (default, backwards-compatible).
 * - `bar`: sits in normal flow, centered, for the 800x100 subtitle-bar where
 *   the line is the single hero of the surface.
 */
export type SubtitleRendererVariant = 'overlay' | 'bar';

export interface SubtitleRendererProps {
  /** Array of subtitle cues */
  cues: SubtitleCue[];
  /** Index of the currently active cue (-1 if none) */
  activeCueIndex: number;
  /** Current playback time in seconds */
  currentTime: number;
  /** Display mode for subtitles */
  displayMode: DisplayMode;
  /** Callback when a word is clicked (only in word-segmented modes) */
  onWordClick?: (word: string, cue: SubtitleCue) => void;
  /** Map of sentence text to translation (from LLM) */
  translationMap?: Map<string, string>;
  /** Layout variant. Defaults to `overlay` (mini bottom-scrim). */
  variant?: SubtitleRendererVariant;
}

interface WordSegmentWithTiming extends WordSegment {
  /** Start time of this word within the cue's time range */
  wordStartTime: number;
  /** End time of this word within the cue's time range */
  wordEndTime: number;
}

/**
 * Calculate word timing based on cue duration and word position.
 * Words are distributed evenly across the cue's time range.
 */
function calculateWordTiming(
  segments: WordSegment[],
  cueStartTime: number,
  cueEndTime: number,
): WordSegmentWithTiming[] {
  const wordSegments = segments.filter((s) => !s.isPunctuation);
  const wordCount = wordSegments.length;

  if (wordCount === 0) {
    return segments.map((s) => ({
      ...s,
      wordStartTime: cueStartTime,
      wordEndTime: cueEndTime,
    }));
  }

  const cueDuration = cueEndTime - cueStartTime;
  const wordDuration = cueDuration / wordCount;

  let wordIndex = 0;
  return segments.map((s) => {
    if (s.isPunctuation) {
      const prevWordEnd =
        wordIndex > 0
          ? cueStartTime + wordIndex * wordDuration
          : cueStartTime;
      return {
        ...s,
        wordStartTime: prevWordEnd,
        wordEndTime: prevWordEnd,
      };
    }

    const wordStartTime = cueStartTime + wordIndex * wordDuration;
    const wordEndTime = wordStartTime + wordDuration;
    wordIndex++;

    return {
      ...s,
      wordStartTime,
      wordEndTime,
    };
  });
}

/**
 * Find the index of the word that is currently active based on currentTime.
 * Returns -1 if no word is active.
 */
function findActiveWordIndex(
  segmentsWithTiming: WordSegmentWithTiming[],
  currentTime: number,
): number {
  for (let i = 0; i < segmentsWithTiming.length; i++) {
    const seg = segmentsWithTiming[i];
    if (!seg.isPunctuation && currentTime >= seg.wordStartTime && currentTime < seg.wordEndTime) {
      return i;
    }
  }
  return -1;
}

/**
 * SubtitleRenderer component displays subtitles in 4 different modes,
 * synced with video playback time.
 */
export function SubtitleRenderer({
  cues,
  activeCueIndex,
  currentTime,
  displayMode,
  onWordClick,
  translationMap,
  variant = 'overlay',
}: SubtitleRendererProps) {
  const activeCue =
    activeCueIndex >= 0 && activeCueIndex < cues.length
      ? cues[activeCueIndex]
      : null;

  const nextCueIndex = useMemo(() => {
    if (activeCueIndex < 0) return -1;
    const nextIndex = activeCueIndex + 1;
    return nextIndex < cues.length ? nextIndex : -1;
  }, [activeCueIndex, cues.length]);

  const wordSegments = useMemo(() => {
    if (!activeCue) return [];
    return segmentWords(activeCue.text);
  }, [activeCue]);

  const segmentsWithTiming = useMemo(() => {
    if (!activeCue || wordSegments.length === 0) return [];
    return calculateWordTiming(wordSegments, activeCue.startTime, activeCue.endTime);
  }, [activeCue, wordSegments]);

  const activeWordIndex = useMemo(() => {
    if (segmentsWithTiming.length === 0) return -1;
    return findActiveWordIndex(segmentsWithTiming, currentTime);
  }, [segmentsWithTiming, currentTime]);

  const translation = useMemo(() => {
    if (!activeCue || !translationMap) return null;
    return translationMap.get(activeCue.text) ?? null;
  }, [activeCue, translationMap]);

  const handleWordClick = useCallback(
    (word: string) => {
      if (activeCue && onWordClick) {
        onWordClick(word, activeCue);
      }
    },
    [activeCue, onWordClick],
  );

  const showContent = activeCue !== null;

  const isWordSegmented =
    displayMode === 'word-segmented' ||
    displayMode === 'word-segmented-translation';

  const showTranslation =
    displayMode === 'word-segmented-translation' ||
    displayMode === 'plain-translation';

  const renderWordSegmented = () => {
    if (!activeCue || segmentsWithTiming.length === 0) return null;

    const wordStyle = variant === 'bar' ? styles.wordBar : styles.word;

    return (
      <div style={styles.wordContainer}>
        {segmentsWithTiming.map((seg, index) => {
          const isActive = index === activeWordIndex;
          const isClickable = !seg.isPunctuation && Boolean(onWordClick);

          return (
            <span
              key={`${seg.startIndex}-${seg.endIndex}`}
              style={{
                ...wordStyle,
                ...(seg.isPunctuation ? styles.punctuation : {}),
                ...(isActive ? styles.activeWord : {}),
                ...(isClickable ? styles.clickableWord : {}),
              }}
              onClick={isClickable ? () => handleWordClick(seg.word) : undefined}
              onKeyDown={
                isClickable
                  ? (e) => {
                      if (e.key === 'Enter' || e.key === ' ') {
                        e.preventDefault();
                        handleWordClick(seg.word);
                      }
                    }
                  : undefined
              }
              role={isClickable ? 'button' : undefined}
              tabIndex={isClickable ? 0 : undefined}
              data-testid={seg.isPunctuation ? 'punctuation' : 'word'}
              data-active={isActive ? 'true' : 'false'}
            >
              {seg.word}
            </span>
          );
        })}
      </div>
    );
  };

  const renderPlain = () => {
    if (!activeCue) return null;
    return (
      <div style={styles.plainContainer} data-testid="plain-text">
        {activeCue.text}
      </div>
    );
  };

  const renderTranslation = () => {
    if (!translation) return null;
    return (
      <div style={styles.translationContainer} data-testid="translation-text">
        {translation}
      </div>
    );
  };

  const containerStyle =
    variant === 'bar' ? styles.containerBar : styles.container;

  return (
    <div
      style={{
        ...containerStyle,
        ...(showContent ? styles.visible : styles.hidden),
      }}
      data-testid="subtitle-renderer"
      data-display-mode={displayMode}
      data-active-cue-index={activeCueIndex}
      data-next-cue-index={nextCueIndex}
    >
      {showContent && (
        <>
          {isWordSegmented ? renderWordSegmented() : renderPlain()}
          {showTranslation && renderTranslation()}
        </>
      )}
    </div>
  );
}

const styles: Record<string, React.CSSProperties> = {
  // Overlay variant: a scrim-backed rounded card floating clear of the mini
  // surface edges so the line reads cleanly over video. The 50%-black scrim is
  // a legibility floor, not decoration.
  container: {
    position: 'absolute',
    bottom: 'var(--space-3)',
    left: '50%',
    transform: 'translateX(-50%)',
    maxWidth: 'calc(100% - var(--space-6))',
    padding: 'var(--space-3) var(--space-4)',
    backgroundColor: 'var(--overlay)',
    borderRadius: 'var(--radius-sm)',
    textAlign: 'center',
    transition: 'opacity 200ms ease-in-out',
    zIndex: 10,
  },
  // Bar variant: in normal flow, centered, the single hero line of the
  // 800x100 teleprompter surface. No scrim card; the bar surface is the frame.
  containerBar: {
    width: '100%',
    maxWidth: '100%',
    textAlign: 'center',
    transition: 'opacity 200ms ease-in-out',
  },
  visible: {
    opacity: 1,
    // Re-enable interaction in case an ancestor slot disables pointer events
    // (the mini overlay wrapper does, to keep the video draggable/clickable
    // outside the scrim card).
    pointerEvents: 'auto',
  },
  hidden: {
    opacity: 0,
    pointerEvents: 'none',
  },
  wordContainer: {
    display: 'flex',
    flexWrap: 'wrap',
    justifyContent: 'center',
    gap: '4px',
  },
  word: {
    display: 'inline-block',
    padding: '2px 4px',
    fontSize: 'var(--font-size-xl)',
    lineHeight: 1.3,
    color: 'var(--text-primary)',
    borderRadius: 'var(--radius-xs)',
    transition: 'background-color 150ms ease, color 150ms ease',
  },
  // Bar words are the brightest, largest type in the product (Display, 24px).
  wordBar: {
    display: 'inline-block',
    padding: '2px 6px',
    fontSize: 'var(--font-size-display)',
    lineHeight: 1.3,
    fontWeight: 500,
    color: 'var(--text-primary)',
    borderRadius: 'var(--radius-xs)',
    transition: 'background-color 150ms ease, color 150ms ease',
  },
  punctuation: {
    color: 'var(--text-secondary)',
    padding: '2px 1px',
  },
  activeWord: {
    backgroundColor: 'var(--accent)',
    color: 'var(--text-primary)',
  },
  clickableWord: {
    cursor: 'pointer',
  },
  plainContainer: {
    fontSize: 'var(--font-size-xl)',
    lineHeight: 1.3,
    fontWeight: 500,
    color: 'var(--text-primary)',
    textWrap: 'balance',
  } as React.CSSProperties,
  translationContainer: {
    marginTop: 'var(--space-2)',
    fontSize: 'var(--font-size-lg)',
    lineHeight: 1.3,
    color: 'var(--text-secondary)',
  },
};

export default SubtitleRenderer;
