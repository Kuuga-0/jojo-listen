import { ArrowBendUpLeft, X } from '@phosphor-icons/react';

export interface OnboardingProps {
  /** Called when the user clicks the dismiss button. */
  onDismiss: () => void;
}

/**
 * Onboarding banner shown above the popover on first launch.
 * Points the user at the menubar icon and lists a tiny keyboard cheatsheet.
 * Persistence is handled by the parent via the `mark_onboarding_shown` Tauri command.
 */
export function Onboarding({ onDismiss }: OnboardingProps) {
  return (
    <div style={styles.root} data-testid="onboarding-banner">
      <div style={styles.pointer} aria-hidden="true">
        <ArrowBendUpLeft weight="regular" size={16} color="var(--accent)" />
      </div>
      <div style={styles.content}>
        <div style={styles.title}>Find JoJo Listen in your menubar.</div>
        <ul style={styles.hintList} data-testid="onboarding-hints">
          <li style={styles.hintRow}>
            <kbd style={styles.kbd}>⌃⌘J</kbd>
            <span style={styles.hintLabel}>Show / hide JoJo Listen</span>
          </li>
          <li style={styles.hintRow}>
            <kbd style={styles.kbd}>Space</kbd>
            <span style={styles.hintLabel}>Play / pause (window focused)</span>
          </li>
          <li style={styles.hintRow}>
            <kbd style={styles.kbd}>⌃⌘P</kbd>
            <span style={styles.hintLabel}>Play / pause from anywhere</span>
          </li>
        </ul>
      </div>
      <button
        type="button"
        style={styles.dismissButton}
        onClick={onDismiss}
        aria-label="Dismiss onboarding"
        data-testid="onboarding-dismiss"
      >
        <X weight="regular" size={14} />
      </button>
    </div>
  );
}

const styles: Record<string, React.CSSProperties> = {
  root: {
    display: 'flex',
    alignItems: 'flex-start',
    gap: 'var(--space-2)',
    padding: 'var(--space-2) var(--space-3)',
    background: 'var(--bg-tertiary)',
    borderBottom: '1px solid var(--border)',
    flexShrink: 0,
  },
  pointer: {
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    marginTop: '2px',
    flexShrink: 0,
  },
  content: {
    display: 'flex',
    flexDirection: 'column',
    gap: '2px',
    flex: 1,
    minWidth: 0,
  },
  title: {
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-sm)',
    fontWeight: 600,
  },
  hintList: {
    listStyle: 'none',
    margin: 0,
    padding: 0,
    display: 'flex',
    flexDirection: 'column',
    gap: '2px',
  },
  hintRow: {
    display: 'flex',
    alignItems: 'center',
    gap: 'var(--space-2)',
    fontSize: 'var(--font-size-xs)',
    color: 'var(--text-secondary)',
  },
  kbd: {
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    minWidth: '36px',
    padding: '1px 4px',
    border: '1px solid var(--border)',
    borderRadius: 'var(--radius-xs)',
    fontFamily: 'var(--font-mono)',
    color: 'var(--text-primary)',
  },
  hintLabel: {
    color: 'var(--text-secondary)',
  },
  dismissButton: {
    width: '24px',
    height: '24px',
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    padding: 0,
    background: 'transparent',
    border: 'none',
    borderRadius: 'var(--radius-xs)',
    color: 'var(--text-secondary)',
    cursor: 'pointer',
    flexShrink: 0,
  },
};
