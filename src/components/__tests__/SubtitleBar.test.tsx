import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen } from '@testing-library/react';
import { SubtitleBar } from '../SubtitleBar';

const mockSetIgnoreCursorEvents = vi.fn().mockResolvedValue(undefined);

vi.mock('@tauri-apps/api/window', () => ({
  getCurrentWindow: vi.fn(() => ({
    setIgnoreCursorEvents: mockSetIgnoreCursorEvents,
  })),
}));

describe('SubtitleBar', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it('renders the provided subtitle content', () => {
    render(
      <SubtitleBar
        isClickThrough={false}
        subtitleContent={<span data-testid="sub-line">Hello world</span>}
      />,
    );

    expect(screen.getByTestId('sub-line')).toBeInTheDocument();
  });

  it('renders the "No subtitle" empty-state copy when no content is provided', () => {
    render(<SubtitleBar isClickThrough={false} />);

    expect(screen.getByText('No subtitle')).toBeInTheDocument();
  });

  it('marks the root container as a Tauri drag region', () => {
    render(<SubtitleBar isClickThrough={false} />);

    const root = screen.getByTestId('subtitle-bar');
    expect(root).toHaveAttribute('data-tauri-drag-region');
  });

  it('opts the content wrapper out of the drag region so word clicks pass through', () => {
    render(<SubtitleBar isClickThrough={false} />);

    const content = screen.getByTestId('subtitle-bar-content');
    expect(content).toHaveAttribute('data-tauri-drag-region', 'false');
  });

  it('uses the default border when click-through is off', () => {
    render(<SubtitleBar isClickThrough={false} />);

    const root = screen.getByTestId('subtitle-bar') as HTMLElement;
    expect(root.style.borderColor).toBe('var(--border)');
  });

  it('swaps the border to the accent tint when click-through is on', () => {
    render(<SubtitleBar isClickThrough={true} />);

    const root = screen.getByTestId('subtitle-bar') as HTMLElement;
    expect(root.style.borderColor).toBe('var(--accent-soft)');
  });

  it('calls setIgnoreCursorEvents(true) when click-through turns on', () => {
    render(<SubtitleBar isClickThrough={true} />);

    expect(mockSetIgnoreCursorEvents).toHaveBeenCalledWith(true);
  });

  it('calls setIgnoreCursorEvents(false) when click-through is off', () => {
    render(<SubtitleBar isClickThrough={false} />);

    expect(mockSetIgnoreCursorEvents).toHaveBeenCalledWith(false);
  });
});
