import { describe, it, expect, vi } from 'vitest';
import { render, screen, fireEvent } from '@testing-library/react';
import { Onboarding } from '../Onboarding';

describe('Onboarding', () => {
  it('renders the menubar pointer copy and keyboard hints', () => {
    render(<Onboarding onDismiss={vi.fn()} />);

    expect(screen.getByTestId('onboarding-banner')).toBeInTheDocument();
    expect(screen.getByText('Find JoJo Listen in your menubar.')).toBeInTheDocument();
    expect(screen.getByText('Show / hide JoJo Listen')).toBeInTheDocument();
    expect(screen.getByText('Play / pause (window focused)')).toBeInTheDocument();
    expect(screen.getByText('Play / pause from anywhere')).toBeInTheDocument();
  });

  it('renders exactly three keyboard hint rows', () => {
    render(<Onboarding onDismiss={vi.fn()} />);

    const hints = screen.getByTestId('onboarding-hints');
    expect(hints.querySelectorAll('li')).toHaveLength(3);
  });

  it('calls onDismiss when dismiss button is clicked', () => {
    const onDismiss = vi.fn();
    render(<Onboarding onDismiss={onDismiss} />);

    fireEvent.click(screen.getByTestId('onboarding-dismiss'));
    expect(onDismiss).toHaveBeenCalledTimes(1);
  });
});
