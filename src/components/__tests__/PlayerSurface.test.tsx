import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen } from '@testing-library/react';
import { PlayerSurface } from '../PlayerSurface';

const mockSetIgnoreCursorEvents = vi.fn().mockResolvedValue(undefined);

vi.mock('@tauri-apps/api/window', () => ({
  getCurrentWindow: vi.fn(() => ({
    setIgnoreCursorEvents: mockSetIgnoreCursorEvents,
  })),
}));

describe('PlayerSurface', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  describe('mini surface', () => {
    it('renders the video child', () => {
      render(
        <PlayerSurface surface="mini" isClickThrough={false}>
          <div data-testid="video-content">Video</div>
        </PlayerSurface>,
      );

      expect(screen.getByTestId('player-surface')).toHaveAttribute(
        'data-surface',
        'mini',
      );
      expect(screen.getByTestId('video-content')).toBeInTheDocument();
    });

    it('renders the native Tauri drag region with no inline label', () => {
      render(
        <PlayerSurface surface="mini" isClickThrough={false}>
          <div>Video</div>
        </PlayerSurface>,
      );

      const dragRegion = screen.getByTestId('drag-region');
      expect(dragRegion).toHaveAttribute('data-tauri-drag-region');
    });

    it('does not render any close button or mode label text', () => {
      render(
        <PlayerSurface surface="mini" isClickThrough={false}>
          <div>Video</div>
        </PlayerSurface>,
      );

      expect(screen.queryByRole('button', { name: /close/i })).toBeNull();
      expect(screen.queryByText(/mini mode/i)).toBeNull();
      expect(screen.queryByText(/always on top/i)).toBeNull();
    });

    it('renders the subtitle overlay when subtitleContent is provided', () => {
      render(
        <PlayerSurface
          surface="mini"
          isClickThrough={false}
          subtitleContent={<div data-testid="subs">Hello</div>}
        >
          <div>Video</div>
        </PlayerSurface>,
      );

      expect(screen.getByTestId('subs')).toBeInTheDocument();
    });
  });

  describe('subtitle-bar surface', () => {
    it('renders the SubtitleBar in place of the mini layout', () => {
      render(
        <PlayerSurface surface="subtitle-bar" isClickThrough={false}>
          <div data-testid="hidden-video">Video</div>
        </PlayerSurface>,
      );

      expect(screen.getByTestId('player-surface')).toHaveAttribute(
        'data-surface',
        'subtitle-bar',
      );
      expect(screen.getByTestId('subtitle-bar')).toBeInTheDocument();
    });

    it('keeps the video child mounted (hidden) for audio continuity', () => {
      render(
        <PlayerSurface surface="subtitle-bar" isClickThrough={false}>
          <div data-testid="hidden-video">Video</div>
        </PlayerSurface>,
      );

      // Still in the tree — just visually hidden.
      expect(screen.getByTestId('hidden-video')).toBeInTheDocument();
    });

    it('does not render the mini drag region in subtitle-bar mode', () => {
      render(
        <PlayerSurface surface="subtitle-bar" isClickThrough={false}>
          <div>Video</div>
        </PlayerSurface>,
      );

      // The mini drag region testid is absent; the subtitle bar itself
      // owns drag via its root data-tauri-drag-region.
      expect(screen.queryByTestId('drag-region')).toBeNull();
    });
  });
});
