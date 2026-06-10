import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import { SettingsPanel } from '../SettingsPanel';

const mockInvoke = vi.fn();
const mockGetItem = vi.fn().mockResolvedValue(null);
const mockSaveItem = vi.fn().mockResolvedValue(undefined);
const mockRemoveItem = vi.fn().mockResolvedValue(undefined);

vi.mock('@tauri-apps/api/core', () => ({
  invoke: (...args: unknown[]) => mockInvoke(...args),
}));

vi.mock('tauri-plugin-keychain', () => ({
  getItem: (...args: unknown[]) => mockGetItem(...args),
  saveItem: (...args: unknown[]) => mockSaveItem(...args),
  removeItem: (...args: unknown[]) => mockRemoveItem(...args),
}));

function defaultInvokeImpl(cmd: string): Promise<unknown> {
  if (cmd === 'get_global_shortcuts_enabled') return Promise.resolve(true);
  if (cmd === 'set_global_shortcuts_enabled') return Promise.resolve(undefined);
  if (cmd === 'get_setting') return Promise.resolve(null);
  if (cmd === 'set_setting') return Promise.resolve(undefined);
  return Promise.resolve(null);
}

describe('SettingsPanel', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockInvoke.mockImplementation((cmd: string) => defaultInvokeImpl(cmd));
    mockGetItem.mockResolvedValue(null);
    mockSaveItem.mockResolvedValue(undefined);
    mockRemoveItem.mockResolvedValue(undefined);
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  describe('Rendering', () => {
    it('renders settings panel as a content screen (no modal overlay)', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('settings-panel')).toBeTruthy();
      });
      expect(screen.queryByTestId('settings-overlay')).toBeNull();
    });

    it('renders all three inline sections (LLM / Keybindings / Display)', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('settings-section-llm')).toBeTruthy();
        expect(screen.getByTestId('settings-section-keybindings')).toBeTruthy();
        expect(screen.getByTestId('settings-section-display')).toBeTruthy();
      });
    });

    it('renders LLM Config inputs', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('api-url-input')).toBeTruthy();
        expect(screen.getByTestId('model-input')).toBeTruthy();
        expect(screen.getByTestId('api-key-input')).toBeTruthy();
      });
    });

    it('renders display section controls', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('subtitle-mode-select')).toBeTruthy();
        expect(screen.getByTestId('playback-speed-select')).toBeTruthy();
        expect(screen.getByTestId('osd-toggle')).toBeTruthy();
      });
    });

    it('has Save and Cancel buttons in footer', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('save-button')).toBeTruthy();
        expect(screen.getByTestId('cancel-button')).toBeTruthy();
      });
    });

    it('has a back caret button in the header', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('settings-back-button')).toBeTruthy();
      });
    });
  });

  describe('LLM Config Section', () => {
    it('loads settings on mount', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(mockInvoke).toHaveBeenCalledWith('get_setting', { key: 'api_url' });
        expect(mockInvoke).toHaveBeenCalledWith('get_setting', { key: 'model' });
        expect(mockInvoke).toHaveBeenCalledWith('get_setting', { key: 'subtitle_mode' });
        expect(mockInvoke).toHaveBeenCalledWith('get_setting', { key: 'playback_speed' });
        expect(mockInvoke).toHaveBeenCalledWith('get_setting', { key: 'osd_enabled' });
      });
    });

    it('loads API key from keychain on mount', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(mockGetItem).toHaveBeenCalledWith('jojo-listen-api-key');
      });
    });

    it('displays API key input with masked value when key exists', async () => {
      mockGetItem.mockResolvedValue('sk-test123456789');

      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('api-key-input')).toBeTruthy();
      });

      await waitFor(() => {
        expect(screen.getByText('Current: ************')).toBeTruthy();
      });
    });

    it('shows clear button when API key exists', async () => {
      mockGetItem.mockResolvedValue('sk-test123456789');

      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('clear-api-key-button')).toBeTruthy();
      });
    });

    it('does not show clear button when API key is empty', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.queryByTestId('clear-api-key-button')).toBeNull();
      });
    });

    it('has Test Connection button', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('test-connection-button')).toBeTruthy();
      });
    });

    it('accepts input in API URL field', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('api-url-input')).toBeTruthy();
      });

      const input = screen.getByTestId('api-url-input');
      fireEvent.change(input, { target: { value: 'https://api.test.com' } });

      expect((input as HTMLInputElement).value).toBe('https://api.test.com');
    });

    it('accepts input in Model field', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('model-input')).toBeTruthy();
      });

      const input = screen.getByTestId('model-input');
      fireEvent.change(input, { target: { value: 'gpt-4o' } });

      expect((input as HTMLInputElement).value).toBe('gpt-4o');
    });

    it('accepts input in API Key field', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('api-key-input')).toBeTruthy();
      });

      const input = screen.getByTestId('api-key-input');
      fireEvent.change(input, { target: { value: 'sk-newkey123' } });

      expect((input as HTMLInputElement).value).toBe('sk-newkey123');
    });

    it('clears API key when clear button is clicked', async () => {
      mockGetItem.mockResolvedValue('sk-test123456789');

      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('clear-api-key-button')).toBeTruthy();
      });

      fireEvent.click(screen.getByTestId('clear-api-key-button'));

      await waitFor(() => {
        expect(mockRemoveItem).toHaveBeenCalledWith('jojo-listen-api-key');
      });
    });
  });

  describe('Keybindings Section', () => {
    it('displays all keyboard shortcut descriptions', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByText('Play / Pause')).toBeTruthy();
        expect(screen.getByText('Seek backward 5s')).toBeTruthy();
        expect(screen.getByText('Seek forward 5s')).toBeTruthy();
        expect(screen.getByText('Previous subtitle')).toBeTruthy();
        expect(screen.getByText('Next subtitle')).toBeTruthy();
        expect(screen.getByText('Set A point')).toBeTruthy();
        expect(screen.getByText('Set B point')).toBeTruthy();
        expect(screen.getByText('Toggle A-B Loop')).toBeTruthy();
        expect(screen.getByText('Clear A-B Loop')).toBeTruthy();
        expect(screen.getByText('Decrease playback speed')).toBeTruthy();
        expect(screen.getByText('Increase playback speed')).toBeTruthy();
        expect(screen.getByText('Cycle player surface')).toBeTruthy();
        expect(screen.getByText('Toggle click-through')).toBeTruthy();
        expect(screen.getByText('Open settings')).toBeTruthy();
        expect(screen.getByText('Close / Exit')).toBeTruthy();
        expect(screen.getByText('Show / hide popover')).toBeTruthy();
      });
    });

    it('renders both bare-key and global twin for each binding', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        // bare-key column
        expect(screen.getByTestId('keybinding-in-Play / Pause')).toBeTruthy();
        // global column
        expect(screen.getByTestId('keybinding-global-Play / Pause')).toBeTruthy();
      });
    });
  });

  describe('Display Section', () => {
    it('renders subtitle mode dropdown with all options', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        const select = screen.getByTestId('subtitle-mode-select') as HTMLSelectElement;
        expect(select).toBeTruthy();
        expect(select.options).toHaveLength(4);
        expect(select.options[0].value).toBe('word-segmented');
        expect(select.options[1].value).toBe('word-segmented-translation');
        expect(select.options[2].value).toBe('plain');
        expect(select.options[3].value).toBe('plain-translation');
      });
    });

    it('renders playback speed dropdown with all options', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        const select = screen.getByTestId('playback-speed-select') as HTMLSelectElement;
        expect(select).toBeTruthy();
        expect(select.options).toHaveLength(5);
        expect(select.options[0].value).toBe('0.5');
        expect(select.options[1].value).toBe('0.75');
        expect(select.options[2].value).toBe('1');
        expect(select.options[3].value).toBe('1.25');
        expect(select.options[4].value).toBe('1.5');
      });
    });

    it('renders OSD toggle checkbox', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        const toggle = screen.getByTestId('osd-toggle') as HTMLInputElement;
        expect(toggle).toBeTruthy();
        expect(toggle.type).toBe('checkbox');
      });
    });

    it('changes subtitle mode when dropdown changes', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        const select = screen.getByTestId('subtitle-mode-select') as HTMLSelectElement;
        fireEvent.change(select, { target: { value: 'plain' } });
        expect(select.value).toBe('plain');
      });
    });

    it('changes playback speed when dropdown changes', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        const select = screen.getByTestId('playback-speed-select') as HTMLSelectElement;
        fireEvent.change(select, { target: { value: '1.25' } });
        expect(select.value).toBe('1.25');
      });
    });

    it('toggles OSD checkbox', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        const toggle = screen.getByTestId('osd-toggle') as HTMLInputElement;
        expect(toggle.checked).toBe(true);
        fireEvent.click(toggle);
        expect(toggle.checked).toBe(false);
      });
    });
  });

  describe('Global shortcuts master switch', () => {
    it('reads initial state from Rust on mount', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(mockInvoke).toHaveBeenCalledWith('get_global_shortcuts_enabled');
      });
    });

    it('renders pressed when enabled', async () => {
      mockInvoke.mockImplementation((cmd: string) => {
        if (cmd === 'get_global_shortcuts_enabled') return Promise.resolve(true);
        return defaultInvokeImpl(cmd);
      });

      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        const toggle = screen.getByTestId('global-shortcuts-toggle');
        expect(toggle.getAttribute('aria-pressed')).toBe('true');
      });
    });

    it('renders unpressed when disabled', async () => {
      mockInvoke.mockImplementation((cmd: string) => {
        if (cmd === 'get_global_shortcuts_enabled') return Promise.resolve(false);
        return defaultInvokeImpl(cmd);
      });

      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        const toggle = screen.getByTestId('global-shortcuts-toggle');
        expect(toggle.getAttribute('aria-pressed')).toBe('false');
      });
    });

    it('calls set_global_shortcuts_enabled when toggled', async () => {
      mockInvoke.mockImplementation((cmd: string) => {
        if (cmd === 'get_global_shortcuts_enabled') return Promise.resolve(true);
        return defaultInvokeImpl(cmd);
      });

      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        const toggle = screen.getByTestId('global-shortcuts-toggle');
        expect(toggle.getAttribute('aria-pressed')).toBe('true');
      });

      fireEvent.click(screen.getByTestId('global-shortcuts-toggle'));

      await waitFor(() => {
        expect(mockInvoke).toHaveBeenCalledWith('set_global_shortcuts_enabled', {
          enabled: false,
        });
      });
    });
  });

  describe('Save and Cancel', () => {
    it('calls onBack when Cancel button is clicked', async () => {
      const onBack = vi.fn();
      render(<SettingsPanel onBack={onBack} />);

      await waitFor(() => {
        expect(screen.getByTestId('cancel-button')).toBeTruthy();
      });

      fireEvent.click(screen.getByTestId('cancel-button'));

      await waitFor(() => {
        expect(onBack).toHaveBeenCalledTimes(1);
      });
    });

    it('calls onBack when back caret button is clicked', async () => {
      const onBack = vi.fn();
      render(<SettingsPanel onBack={onBack} />);

      await waitFor(() => {
        expect(screen.getByTestId('settings-back-button')).toBeTruthy();
      });

      fireEvent.click(screen.getByTestId('settings-back-button'));

      await waitFor(() => {
        expect(onBack).toHaveBeenCalledTimes(1);
      });
    });

    it('saves settings and calls onBack when Save button is clicked', async () => {
      const onBack = vi.fn();

      render(<SettingsPanel onBack={onBack} />);

      await waitFor(() => {
        expect(screen.getByTestId('save-button')).toBeTruthy();
      });

      fireEvent.click(screen.getByTestId('save-button'));

      await waitFor(() => {
        expect(mockInvoke).toHaveBeenCalledWith('set_setting', { key: 'api_url', value: expect.any(String) });
        expect(mockInvoke).toHaveBeenCalledWith('set_setting', { key: 'model', value: expect.any(String) });
        expect(mockInvoke).toHaveBeenCalledWith('set_setting', { key: 'subtitle_mode', value: expect.any(String) });
        expect(mockInvoke).toHaveBeenCalledWith('set_setting', { key: 'playback_speed', value: expect.any(String) });
        expect(mockInvoke).toHaveBeenCalledWith('set_setting', { key: 'osd_enabled', value: expect.any(String) });
        expect(onBack).toHaveBeenCalledTimes(1);
      });
    });

    it('saves API key to keychain when save is clicked', async () => {
      const onBack = vi.fn();

      render(<SettingsPanel onBack={onBack} />);

      await waitFor(() => {
        expect(screen.getByTestId('api-key-input')).toBeTruthy();
      });

      fireEvent.change(screen.getByTestId('api-key-input'), { target: { value: 'sk-newkey123' } });

      await waitFor(() => {
        expect(screen.getByTestId('save-button')).toBeTruthy();
      });

      fireEvent.click(screen.getByTestId('save-button'));

      await waitFor(() => {
        expect(mockSaveItem).toHaveBeenCalledWith('jojo-listen-api-key', 'sk-newkey123');
      });
    });

    it('does not save API key when key is empty', async () => {
      const onBack = vi.fn();

      render(<SettingsPanel onBack={onBack} />);

      await waitFor(() => {
        expect(screen.getByTestId('save-button')).toBeTruthy();
      });

      fireEvent.click(screen.getByTestId('save-button'));

      await waitFor(() => {
        expect(mockSaveItem).not.toHaveBeenCalled();
      });
    });

    it('shows saving state when isSaving is true', async () => {
      mockInvoke.mockImplementation((cmd: string) => {
        if (cmd === 'get_global_shortcuts_enabled') return Promise.resolve(true);
        if (cmd === 'set_setting') return new Promise(() => {});
        return Promise.resolve(null);
      });
      const onBack = vi.fn();

      render(<SettingsPanel onBack={onBack} />);

      await waitFor(() => {
        expect(screen.getByTestId('save-button')).toBeTruthy();
      });

      fireEvent.click(screen.getByTestId('save-button'));

      await waitFor(() => {
        expect(screen.getByText('Saving...')).toBeTruthy();
      });
    });
  });

  describe('Connection Test', () => {
    it('shows success message when connection test succeeds', async () => {
      vi.stubGlobal('fetch', vi.fn().mockResolvedValue({
        ok: true,
        status: 200,
      }));

      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('api-key-input')).toBeTruthy();
      });

      fireEvent.change(screen.getByTestId('api-key-input'), { target: { value: 'sk-test' } });

      await waitFor(() => {
        expect(screen.getByTestId('test-connection-button')).toBeTruthy();
      });

      fireEvent.click(screen.getByTestId('test-connection-button'));

      await waitFor(() => {
        expect(screen.getByTestId('connection-success')).toBeTruthy();
      }, { timeout: 3000 });

      vi.stubGlobal('fetch', undefined);
    });

    it('shows error message when connection test fails', async () => {
      vi.stubGlobal('fetch', vi.fn().mockResolvedValue({
        ok: false,
        status: 401,
      }));

      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('api-key-input')).toBeTruthy();
      });

      fireEvent.change(screen.getByTestId('api-key-input'), { target: { value: 'sk-invalid' } });

      await waitFor(() => {
        expect(screen.getByTestId('test-connection-button')).toBeTruthy();
      });

      fireEvent.click(screen.getByTestId('test-connection-button'));

      await waitFor(() => {
        expect(screen.getByTestId('connection-error')).toBeTruthy();
      }, { timeout: 3000 });

      vi.stubGlobal('fetch', undefined);
    });

    it('disables test button when API key is empty', async () => {
      render(<SettingsPanel onBack={vi.fn()} />);

      await waitFor(() => {
        expect(screen.getByTestId('test-connection-button')).toBeTruthy();
      });

      const button = screen.getByTestId('test-connection-button') as HTMLButtonElement;
      expect(button.disabled).toBe(true);
    });
  });
});
