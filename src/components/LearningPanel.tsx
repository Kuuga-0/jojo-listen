import { Minus, Plus } from '@phosphor-icons/react';
import type { LineState } from '../hooks/useLearningState';
import type { SubtitleCue } from '../lib/subtitle/types';

/** Short label for each 100LS Step, shown beside the number. */
const STEP_LABELS: Record<number, string> = {
  1: 'Blind',
  2: 'Native',
  3: 'Lookup',
  4: 'Shadow',
  5: '×100',
};

export interface LearningPanelProps {
  /** Current advisory Step (1..5). */
  step: number;
  passCount: number;
  passTarget: number;
  /** Per-cue-index line state (drill count + needs-work). */
  lines: Map<number, LineState>;
  /** Target-track cues, used to render Needs-work line text. */
  cues: SubtitleCue[];
  onSetStep: (step: number) => void;
  onAdjustPass: (delta: number) => void;
  /** Jump playback to a cue (Needs-work review). */
  onSeekToCue?: (cueIndex: number) => void;
}

/**
 * The 100LS cockpit for the loaded Clip, shown in the Popover.
 *
 * Three quiet rows, hairline-divided, never boxed:
 * - Step selector (1..5), advisory — clicking sets the Clip's current Step.
 * - Pass progress toward the "100", with manual +/- correction and a 1px
 *   Iris-soft progress underlay (the same data-texture language as the
 *   library rows — not a filled bar, not a card).
 * - Needs-work (待加强) review list, only present when lines are marked.
 */
export function LearningPanel({
  step,
  passCount,
  passTarget,
  lines,
  cues,
  onSetStep,
  onAdjustPass,
  onSeekToCue,
}: LearningPanelProps) {
  const passPct = passTarget > 0 ? Math.min(100, (passCount / passTarget) * 100) : 0;

  const needsWork = [...lines.entries()]
    .filter(([, s]) => s.needsWork)
    .map(([cueIndex]) => cueIndex)
    .sort((a, b) => a - b);

  return (
    <section style={styles.root} data-testid="learning-panel">
      <div style={styles.label}>100LS · {STEP_LABELS[step] ?? ''}</div>

      {/* Step selector */}
      <div style={styles.stepRow} role="group" aria-label="100LS step">
        {[1, 2, 3, 4, 5].map((s) => {
          const active = s === step;
          return (
            <button
              key={s}
              type="button"
              style={{ ...styles.stepDot, ...(active ? styles.stepDotActive : {}) }}
              onClick={() => onSetStep(s)}
              aria-pressed={active}
              aria-label={`Step ${s}: ${STEP_LABELS[s]}`}
              title={`Step ${s} · ${STEP_LABELS[s]}`}
              data-testid={`step-dot-${s}`}
              data-active={active ? 'true' : 'false'}
            >
              {s}
            </button>
          );
        })}
      </div>

      {/* Pass progress */}
      <div style={styles.passRow}>
        <span style={styles.passCaption}>Pass</span>
        <div style={styles.passControls}>
          <button
            type="button"
            style={styles.passButton}
            onClick={() => onAdjustPass(-1)}
            aria-label="Decrease pass count"
            disabled={passCount <= 0}
            data-testid="pass-decrement"
          >
            <Minus weight="bold" size={12} />
          </button>
          <span style={styles.passValue} data-testid="pass-value">
            {passCount} / {passTarget}
          </span>
          <button
            type="button"
            style={styles.passButton}
            onClick={() => onAdjustPass(1)}
            aria-label="Increase pass count"
            data-testid="pass-increment"
          >
            <Plus weight="bold" size={12} />
          </button>
        </div>
      </div>
      <div style={styles.passTrack} aria-hidden="true">
        <span style={{ ...styles.passFill, width: `${passPct}%` }} />
      </div>

      {/* Needs-work review */}
      {needsWork.length > 0 && (
        <div style={styles.needsWork} data-testid="needs-work-list">
          <div style={styles.needsWorkLabel}>待加强 · {needsWork.length}</div>
          <ul style={styles.needsWorkUl}>
            {needsWork.map((cueIndex) => {
              const cue = cues[cueIndex];
              if (!cue) return null;
              return (
                <li key={cueIndex} style={styles.needsWorkLi}>
                  <button
                    type="button"
                    style={styles.needsWorkButton}
                    onClick={() => onSeekToCue?.(cueIndex)}
                    title={cue.text}
                    data-testid={`needs-work-row-${cueIndex}`}
                  >
                    {cue.text}
                  </button>
                </li>
              );
            })}
          </ul>
        </div>
      )}
    </section>
  );
}

const styles = {
  root: {
    display: 'flex',
    flexDirection: 'column',
    gap: 'var(--space-2)',
    padding: 'var(--space-3) var(--space-4)',
    borderBottom: '1px solid var(--border)',
    flexShrink: 0,
  },
  label: {
    fontSize: 'var(--font-size-sm)',
    fontWeight: 600,
    color: 'var(--text-muted)',
    textTransform: 'uppercase',
    letterSpacing: '0.04em',
  },
  stepRow: {
    display: 'flex',
    gap: 'var(--space-2)',
  },
  stepDot: {
    flex: 1,
    height: '28px',
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    background: 'transparent',
    border: '1px solid var(--border)',
    borderRadius: 'var(--radius-xs)',
    color: 'var(--text-secondary)',
    fontFamily: 'var(--font-mono)',
    fontSize: 'var(--font-size-sm)',
    cursor: 'pointer',
    transition: 'border-color var(--motion-fast), color var(--motion-fast)',
  },
  // The active Step is the one lit element here — but a hairline Iris ring, not
  // a fill, so it never competes with the live subtitle word for "the" accent.
  stepDotActive: {
    borderColor: 'var(--accent)',
    color: 'var(--text-primary)',
    boxShadow: 'inset 0 0 0 1px var(--accent)',
  },
  passRow: {
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'space-between',
  },
  passCaption: {
    fontSize: 'var(--font-size-sm)',
    color: 'var(--text-secondary)',
  },
  passControls: {
    display: 'flex',
    alignItems: 'center',
    gap: 'var(--space-2)',
  },
  passButton: {
    width: '20px',
    height: '20px',
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    padding: 0,
    background: 'transparent',
    border: '1px solid var(--border)',
    borderRadius: 'var(--radius-xs)',
    color: 'var(--text-primary)',
    cursor: 'pointer',
    transition: 'background-color var(--motion-fast)',
  },
  passValue: {
    minWidth: '56px',
    textAlign: 'center',
    fontFamily: 'var(--font-mono)',
    fontSize: 'var(--font-size-sm)',
    color: 'var(--text-primary)',
  },
  passTrack: {
    position: 'relative',
    width: '100%',
    height: '1px',
    background: 'var(--border)',
  },
  passFill: {
    position: 'absolute',
    left: 0,
    top: 0,
    height: '1px',
    background: 'var(--accent)',
  },
  needsWork: {
    display: 'flex',
    flexDirection: 'column',
    gap: 'var(--space-1)',
    maxHeight: '96px',
    overflowY: 'auto',
  },
  needsWorkLabel: {
    fontSize: 'var(--font-size-sm)',
    color: 'var(--text-muted)',
  },
  needsWorkUl: {
    listStyle: 'none',
    margin: 0,
    padding: 0,
  },
  needsWorkLi: {
    margin: 0,
  },
  needsWorkButton: {
    width: '100%',
    textAlign: 'left',
    background: 'transparent',
    border: 'none',
    padding: 'var(--space-1) 0',
    color: 'var(--text-secondary)',
    fontSize: 'var(--font-size-sm)',
    fontFamily: 'var(--font-family)',
    cursor: 'pointer',
    overflow: 'hidden',
    textOverflow: 'ellipsis',
    whiteSpace: 'nowrap',
  },
} satisfies Record<string, React.CSSProperties>;

export default LearningPanel;
