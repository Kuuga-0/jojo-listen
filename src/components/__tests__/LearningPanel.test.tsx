import { describe, it, expect, vi } from 'vitest';
import { render, screen, fireEvent } from '@testing-library/react';
import { LearningPanel } from '../LearningPanel';
import type { LineState } from '../../hooks/useLearningState';
import type { SubtitleCue } from '../../lib/subtitle/types';

const cues: SubtitleCue[] = [
  { id: '1', startTime: 0, endTime: 2, text: 'first line', originalText: 'first line' },
  { id: '2', startTime: 2, endTime: 4, text: 'second line', originalText: 'second line' },
  { id: '3', startTime: 4, endTime: 6, text: 'third line', originalText: 'third line' },
];

function setup(overrides: Partial<React.ComponentProps<typeof LearningPanel>> = {}) {
  const onSetStep = vi.fn();
  const onAdjustPass = vi.fn();
  const onSeekToCue = vi.fn();
  render(
    <LearningPanel
      step={3}
      passCount={7}
      passTarget={100}
      lines={new Map<number, LineState>()}
      cues={cues}
      onSetStep={onSetStep}
      onAdjustPass={onAdjustPass}
      onSeekToCue={onSeekToCue}
      {...overrides}
    />,
  );
  return { onSetStep, onAdjustPass, onSeekToCue };
}

describe('LearningPanel', () => {
  it('marks the current step active and lets you change it', () => {
    const { onSetStep } = setup({ step: 3 });
    expect(screen.getByTestId('step-dot-3').getAttribute('data-active')).toBe('true');
    expect(screen.getByTestId('step-dot-1').getAttribute('data-active')).toBe('false');
    fireEvent.click(screen.getByTestId('step-dot-5'));
    expect(onSetStep).toHaveBeenCalledWith(5);
  });

  it('shows pass progress and adjusts via +/-', () => {
    const { onAdjustPass } = setup({ passCount: 7, passTarget: 100 });
    expect(screen.getByTestId('pass-value').textContent).toBe('7 / 100');
    fireEvent.click(screen.getByTestId('pass-increment'));
    expect(onAdjustPass).toHaveBeenCalledWith(1);
    fireEvent.click(screen.getByTestId('pass-decrement'));
    expect(onAdjustPass).toHaveBeenCalledWith(-1);
  });

  it('disables the decrement at zero passes', () => {
    setup({ passCount: 0 });
    expect((screen.getByTestId('pass-decrement') as HTMLButtonElement).disabled).toBe(true);
  });

  it('renders the Needs-work list and seeks to a marked line', () => {
    const lines = new Map<number, LineState>([
      [0, { drillCount: 2, needsWork: true }],
      [2, { drillCount: 0, needsWork: true }],
      [1, { drillCount: 5, needsWork: false }],
    ]);
    const { onSeekToCue } = setup({ lines });
    const list = screen.getByTestId('needs-work-list');
    expect(list.textContent).toContain('待加强 · 2');
    expect(screen.getByTestId('needs-work-row-0')).toBeTruthy();
    expect(screen.getByTestId('needs-work-row-2')).toBeTruthy();
    expect(screen.queryByTestId('needs-work-row-1')).toBeNull();
    fireEvent.click(screen.getByTestId('needs-work-row-2'));
    expect(onSeekToCue).toHaveBeenCalledWith(2);
  });

  it('omits the Needs-work list when nothing is marked', () => {
    setup();
    expect(screen.queryByTestId('needs-work-list')).toBeNull();
  });
});
