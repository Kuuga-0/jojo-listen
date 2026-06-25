import { useState, useEffect, useCallback } from 'react';
import { invoke } from '@tauri-apps/api/core';
import { CaretLeft, ToggleLeft, ToggleRight } from '@phosphor-icons/react';
import { getItem, saveItem, removeItem } from 'tauri-plugin-keychain';

export type SubtitleMode = 'word-segmented' | 'word-segmented-translation' | 'plain' | 'plain-translation';
export type PlaybackSpeed = 0.5 | 0.75 | 1.0 | 1.25 | 1.5;

const API_KEY_ID = 'jojo-listen-api-key';

interface Settings {
  apiUrl: string;
  model: string;
  subtitleMode: SubtitleMode;
  playbackSpeed: PlaybackSpeed;
  osdEnabled: boolean;
  /** Overlay opacity for the player surfaces (covert blend-in), 0.1–1. */
  overlayOpacity: number;
}

const DEFAULT_SETTINGS: Settings = {
  apiUrl: 'https://api.openai.com/v1',
  model: 'gpt-4o-mini',
  subtitleMode: 'word-segmented',
  playbackSpeed: 1.0,
  osdEnabled: true,
  overlayOpacity: 1,
};

interface Keybinding {
  /** In-window bare key. */
  inWindow: string;
  /** Global twin key character (used after the modifier prefix). */
  globalKey: string;
  description: string;
}

const KEYBINDINGS: Keybinding[] = [
  { inWindow: 'Space', globalKey: 'P', description: 'Play / Pause' },
  { inWindow: 'ArrowLeft', globalKey: '[', description: 'Seek backward 5s' },
  { inWindow: 'ArrowRight', globalKey: ']', description: 'Seek forward 5s' },
  { inWindow: 'ArrowUp', globalKey: ';', description: 'Previous subtitle' },
  { inWindow: 'ArrowDown', globalKey: "'", description: 'Next subtitle' },
  { inWindow: '1', globalKey: 'A', description: 'Set A point' },
  { inWindow: '2', globalKey: 'B', description: 'Set B point' },
  { inWindow: '3', globalKey: 'L', description: 'Toggle A-B Loop' },
  { inWindow: '4', globalKey: 'K', description: 'Clear A-B Loop' },
  { inWindow: '[', globalKey: '-', description: 'Decrease playback speed' },
  { inWindow: ']', globalKey: '=', description: 'Increase playback speed' },
  { inWindow: 's', globalKey: 'S', description: 'Cycle player surface' },
  { inWindow: 't', globalKey: 'T', description: 'Toggle click-through' },
  { inWindow: ',', globalKey: ',', description: 'Open settings' },
  { inWindow: 'Escape', globalKey: 'Esc', description: 'Close / Exit' },
  { inWindow: '-', globalKey: 'J', description: 'Show / hide popover' },
];

function isMacPlatform(): boolean {
  if (typeof navigator === 'undefined') return true;
  const platform = navigator.platform || '';
  return /Mac|iPhone|iPod|iPad/i.test(platform);
}

function formatGlobalBinding(globalKey: string, mac: boolean): string {
  if (mac) {
    return `⌃⌘${globalKey}`;
  }
  return `Ctrl+Alt+${globalKey}`;
}

export interface SettingsPanelProps {
  onBack: () => void;
}

export function SettingsPanel({ onBack }: SettingsPanelProps) {
  const [settings, setSettings] = useState<Settings>(DEFAULT_SETTINGS);
  const [apiKey, setApiKey] = useState('');
  const [apiKeyMasked, setApiKeyMasked] = useState('');
  const [isTestingConnection, setIsTestingConnection] = useState(false);
  const [connectionTestResult, setConnectionTestResult] = useState<'success' | 'error' | null>(null);
  const [isSaving, setIsSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [globalShortcutsEnabled, setGlobalShortcutsEnabled] = useState(true);
  const [mac] = useState(isMacPlatform());

  useEffect(() => {
    loadSettings();
    loadApiKey();
    loadGlobalShortcutsEnabled();
  }, []);

  const loadSettings = async () => {
    try {
      const [apiUrl, model, subtitleMode, playbackSpeed, osdEnabled, overlayOpacity] =
        await Promise.all([
          invoke<string | null>('get_setting', { key: 'api_url' }),
          invoke<string | null>('get_setting', { key: 'model' }),
          invoke<string | null>('get_setting', { key: 'subtitle_mode' }),
          invoke<string | null>('get_setting', { key: 'playback_speed' }),
          invoke<string | null>('get_setting', { key: 'osd_enabled' }),
          invoke<string | null>('get_setting', { key: 'overlay_opacity' }),
        ]);

      const parsedOpacity = overlayOpacity ? parseFloat(overlayOpacity) : NaN;

      setSettings({
        apiUrl: apiUrl ?? DEFAULT_SETTINGS.apiUrl,
        model: model ?? DEFAULT_SETTINGS.model,
        subtitleMode: (subtitleMode as SubtitleMode) ?? DEFAULT_SETTINGS.subtitleMode,
        playbackSpeed: playbackSpeed ? parseFloat(playbackSpeed) as PlaybackSpeed : DEFAULT_SETTINGS.playbackSpeed,
        osdEnabled: osdEnabled !== 'false',
        overlayOpacity: Number.isNaN(parsedOpacity)
          ? DEFAULT_SETTINGS.overlayOpacity
          : Math.min(1, Math.max(0.1, parsedOpacity)),
      });
    } catch (err) {
      console.error('Failed to load settings:', err);
    }
  };

  const loadApiKey = async () => {
    try {
      const key = await getItem(API_KEY_ID);
      if (key) {
        setApiKey(key);
        setApiKeyMasked('*'.repeat(Math.min(key.length, 12)));
      } else {
        setApiKey('');
        setApiKeyMasked('');
      }
    } catch (err) {
      console.error('Failed to load API key:', err);
    }
  };

  const loadGlobalShortcutsEnabled = async () => {
    try {
      const enabled = await invoke<boolean>('get_global_shortcuts_enabled');
      setGlobalShortcutsEnabled(Boolean(enabled));
    } catch (err) {
      console.error('Failed to load global shortcuts state:', err);
    }
  };

  const handleToggleGlobalShortcuts = useCallback(async () => {
    const next = !globalShortcutsEnabled;
    setGlobalShortcutsEnabled(next);
    try {
      await invoke('set_global_shortcuts_enabled', { enabled: next });
    } catch (err) {
      console.error('Failed to toggle global shortcuts:', err);
      setGlobalShortcutsEnabled(!next);
      setError(`Failed to update global shortcuts: ${err}`);
    }
  }, [globalShortcutsEnabled]);

  const testConnection = useCallback(async () => {
    setIsTestingConnection(true);
    setConnectionTestResult(null);
    setError(null);

    try {
      const testResponse = await fetch(`${settings.apiUrl}/chat/completions`, {
        method: 'POST',
        headers: {
          'Authorization': `Bearer ${apiKey}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          model: settings.model,
          messages: [{ role: 'user', content: 'Hi' }],
          max_tokens: 5,
        }),
      });

      if (testResponse.ok) {
        setConnectionTestResult('success');
      } else if (testResponse.status === 401) {
        setError('Invalid API key');
        setConnectionTestResult('error');
      } else {
        setError(`Connection failed: ${testResponse.status}`);
        setConnectionTestResult('error');
      }
    } catch {
      setError('Connection failed: Network error');
      setConnectionTestResult('error');
    } finally {
      setIsTestingConnection(false);
    }
  }, [settings.apiUrl, settings.model, apiKey]);

  const handleSave = useCallback(async () => {
    setIsSaving(true);
    setError(null);

    try {
      await Promise.all([
        invoke('set_setting', { key: 'api_url', value: settings.apiUrl }),
        invoke('set_setting', { key: 'model', value: settings.model }),
        invoke('set_setting', { key: 'subtitle_mode', value: settings.subtitleMode }),
        invoke('set_setting', { key: 'playback_speed', value: String(settings.playbackSpeed) }),
        invoke('set_setting', { key: 'osd_enabled', value: String(settings.osdEnabled) }),
        invoke('set_setting', { key: 'overlay_opacity', value: String(settings.overlayOpacity) }),
      ]);

      if (apiKey) {
        await saveItem(API_KEY_ID, apiKey);
      }

      onBack();
    } catch (err) {
      setError(`Failed to save settings: ${err}`);
    } finally {
      setIsSaving(false);
    }
  }, [settings, apiKey, onBack]);

  const handleClearApiKey = useCallback(async () => {
    try {
      await removeItem(API_KEY_ID);
      setApiKey('');
      setApiKeyMasked('');
    } catch (err) {
      console.error('Failed to clear API key:', err);
    }
  }, []);

  return (
    <div style={styles.root} data-testid="settings-panel">
      <header style={styles.header} data-testid="settings-header">
        <div style={styles.headerLeft}>
          <button
            type="button"
            style={styles.iconButton}
            onClick={onBack}
            aria-label="Back to library"
            data-testid="settings-back-button"
          >
            <CaretLeft weight="regular" size={16} />
          </button>
          <span style={styles.title}>Settings</span>
        </div>
      </header>

      <div style={styles.scroll} data-testid="settings-scroll">
        {/* ====== LLM Section ====== */}
        <section style={styles.section} data-testid="settings-section-llm">
          <div style={styles.sectionLabel}>LLM</div>

          <div style={styles.field}>
            <label style={styles.label} htmlFor="api-url">API URL</label>
            <input
              id="api-url"
              type="text"
              value={settings.apiUrl}
              onChange={(e) => setSettings({ ...settings, apiUrl: e.target.value })}
              style={styles.input}
              placeholder="https://api.openai.com/v1"
              data-testid="api-url-input"
            />
          </div>

          <div style={styles.field}>
            <label style={styles.label} htmlFor="model">Model</label>
            <input
              id="model"
              type="text"
              value={settings.model}
              onChange={(e) => setSettings({ ...settings, model: e.target.value })}
              style={styles.input}
              placeholder="gpt-4o-mini"
              data-testid="model-input"
            />
          </div>

          <div style={styles.field}>
            <label style={styles.label} htmlFor="api-key">API Key</label>
            <div style={styles.apiKeyContainer}>
              <input
                id="api-key"
                type="password"
                value={apiKey}
                onChange={(e) => {
                  setApiKey(e.target.value);
                  setApiKeyMasked(e.target.value ? '*'.repeat(Math.min(e.target.value.length, 12)) : '');
                }}
                style={styles.input}
                placeholder="Enter API key"
                data-testid="api-key-input"
              />
              {apiKeyMasked && (
                <button
                  style={styles.clearButton}
                  onClick={handleClearApiKey}
                  data-testid="clear-api-key-button"
                  type="button"
                >
                  Clear
                </button>
              )}
            </div>
            {apiKeyMasked && <div style={styles.maskedKey}>Current: {apiKeyMasked}</div>}
          </div>

          <div style={styles.buttonRow}>
            <button
              style={styles.testButton}
              onClick={testConnection}
              disabled={isTestingConnection || !apiKey}
              data-testid="test-connection-button"
              type="button"
            >
              {isTestingConnection ? 'Testing...' : 'Test Connection'}
            </button>
          </div>

          {connectionTestResult === 'success' && (
            <div style={styles.successMessage} data-testid="connection-success">Connection successful!</div>
          )}
          {connectionTestResult === 'error' && (
            <div style={styles.errorMessage} data-testid="connection-error">{error || 'Connection failed'}</div>
          )}
        </section>

        {/* ====== Keybindings Section ====== */}
        <section style={styles.section} data-testid="settings-section-keybindings">
          <div style={styles.sectionLabel}>Keybindings</div>

          <div
            style={styles.toggleRow}
            data-testid="global-shortcuts-toggle-row"
          >
            <div style={styles.toggleRowText}>
              <div style={styles.toggleRowTitle}>Enable global shortcuts</div>
              <div style={styles.toggleRowHint}>
                {mac ? 'Control + Command + key works anywhere.' : 'Ctrl + Alt + key works anywhere.'}
              </div>
            </div>
            <button
              type="button"
              role="switch"
              aria-pressed={globalShortcutsEnabled}
              aria-label="Toggle global shortcuts"
              style={styles.switchButton}
              onClick={handleToggleGlobalShortcuts}
              data-testid="global-shortcuts-toggle"
            >
              {globalShortcutsEnabled ? (
                <ToggleRight weight="fill" size={24} color="var(--accent)" />
              ) : (
                <ToggleLeft weight="regular" size={24} color="var(--text-muted)" />
              )}
            </button>
          </div>

          <div style={styles.keybindingList} data-testid="keybindings-list">
            <div style={styles.keybindingHeaderRow}>
              <span style={styles.keybindingHeaderCell}>In window</span>
              <span style={styles.keybindingHeaderCell}>Global</span>
              <span style={styles.keybindingHeaderDescription}>Action</span>
            </div>
            {KEYBINDINGS.map((binding) => (
              <div
                key={binding.description}
                style={styles.keybindingItem}
                data-testid={`keybinding-${binding.inWindow.toLowerCase().replace(/\s/g, '-')}`}
              >
                <kbd style={styles.key} data-testid={`keybinding-in-${binding.description}`}>
                  {binding.inWindow}
                </kbd>
                <kbd
                  style={styles.keyGlobal}
                  data-testid={`keybinding-global-${binding.description}`}
                >
                  {formatGlobalBinding(binding.globalKey, mac)}
                </kbd>
                <span style={styles.keyDescription}>{binding.description}</span>
              </div>
            ))}
          </div>
        </section>

        {/* ====== Display Section ====== */}
        <section style={styles.section} data-testid="settings-section-display">
          <div style={styles.sectionLabel}>Display</div>

          <div style={styles.field}>
            <label style={styles.label} htmlFor="subtitle-mode">Default Subtitle Mode</label>
            <select
              id="subtitle-mode"
              value={settings.subtitleMode}
              onChange={(e) => setSettings({ ...settings, subtitleMode: e.target.value as SubtitleMode })}
              style={styles.select}
              data-testid="subtitle-mode-select"
            >
              <option value="word-segmented">Word Segmented</option>
              <option value="word-segmented-translation">Word Segmented + Translation</option>
              <option value="plain">Plain Text</option>
              <option value="plain-translation">Plain Text + Translation</option>
            </select>
          </div>

          <div style={styles.field}>
            <label style={styles.label} htmlFor="playback-speed">Default Playback Speed</label>
            <select
              id="playback-speed"
              value={settings.playbackSpeed}
              onChange={(e) => setSettings({ ...settings, playbackSpeed: parseFloat(e.target.value) as PlaybackSpeed })}
              style={styles.select}
              data-testid="playback-speed-select"
            >
              <option value="0.5">0.5x</option>
              <option value="0.75">0.75x</option>
              <option value="1">1.0x</option>
              <option value="1.25">1.25x</option>
              <option value="1.5">1.5x</option>
            </select>
          </div>

          <div style={styles.field}>
            <label style={styles.checkboxLabel}>
              <input
                type="checkbox"
                checked={settings.osdEnabled}
                onChange={(e) => setSettings({ ...settings, osdEnabled: e.target.checked })}
                style={styles.checkbox}
                data-testid="osd-toggle"
              />
              Enable On-Screen Display (OSD)
            </label>
          </div>

          <div style={styles.field}>
            <label style={styles.label} htmlFor="overlay-opacity">
              Overlay opacity — {Math.round(settings.overlayOpacity * 100)}%
            </label>
            <input
              id="overlay-opacity"
              type="range"
              min="0.1"
              max="1"
              step="0.05"
              value={settings.overlayOpacity}
              onChange={(e) =>
                setSettings({ ...settings, overlayOpacity: parseFloat(e.target.value) })
              }
              data-testid="overlay-opacity-slider"
            />
          </div>
        </section>

        {error && (
          <div style={styles.errorMessage} data-testid="settings-error">{error}</div>
        )}
      </div>

      <div style={styles.footer}>
        <button style={styles.cancelButton} onClick={onBack} data-testid="cancel-button" type="button">
          Cancel
        </button>
        <button style={styles.saveButton} onClick={handleSave} disabled={isSaving} data-testid="save-button" type="button">
          {isSaving ? 'Saving...' : 'Save'}
        </button>
      </div>
    </div>
  );
}

const styles: Record<string, React.CSSProperties> = {
  root: {
    width: '100%',
    height: '100%',
    display: 'flex',
    flexDirection: 'column',
    background: 'transparent',
    color: 'var(--text-primary)',
    overflow: 'hidden',
  },
  header: {
    height: 'var(--chrome-title-bar-height)',
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'space-between',
    padding: '0 var(--space-4)',
    borderBottom: '1px solid var(--border)',
    flexShrink: 0,
  },
  headerLeft: {
    display: 'flex',
    alignItems: 'center',
    gap: 'var(--space-2)',
  },
  iconButton: {
    width: '28px',
    height: '28px',
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    padding: 0,
    background: 'transparent',
    border: 'none',
    borderRadius: 'var(--radius-xs)',
    color: 'var(--text-primary)',
    cursor: 'pointer',
    transition: 'background-color var(--motion-fast)',
  },
  title: {
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-md)',
    fontWeight: 600,
  },
  scroll: {
    flex: 1,
    overflowY: 'auto',
    padding: 'var(--space-3) var(--space-4)',
    display: 'flex',
    flexDirection: 'column',
    gap: 'var(--space-4)',
  },
  section: {
    display: 'flex',
    flexDirection: 'column',
    gap: 'var(--space-3)',
    paddingBottom: 'var(--space-3)',
    borderBottom: '1px solid var(--border)',
  },
  sectionLabel: {
    fontSize: 'var(--font-size-sm)',
    fontWeight: 600,
    color: 'var(--text-muted)',
    textTransform: 'uppercase',
    letterSpacing: '0.04em',
  },
  field: {
    display: 'flex',
    flexDirection: 'column',
    gap: 'var(--space-1)',
  },
  label: {
    color: 'var(--text-secondary)',
    fontSize: 'var(--font-size-sm)',
    fontWeight: 500,
  },
  input: {
    padding: '8px 10px',
    borderRadius: 'var(--radius-sm)',
    border: '1px solid var(--border)',
    backgroundColor: 'var(--input-bg)',
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-sm)',
    outline: 'none',
    transition: 'border-color var(--motion-fast)',
    width: '100%',
    boxSizing: 'border-box',
  },
  select: {
    padding: '8px 10px',
    borderRadius: 'var(--radius-sm)',
    border: '1px solid var(--border)',
    backgroundColor: 'var(--input-bg)',
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-sm)',
    outline: 'none',
    cursor: 'pointer',
    width: '100%',
    boxSizing: 'border-box',
  },
  apiKeyContainer: {
    display: 'flex',
    gap: 'var(--space-2)',
    alignItems: 'center',
  },
  clearButton: {
    padding: '6px 10px',
    borderRadius: 'var(--radius-xs)',
    border: '1px solid var(--border)',
    backgroundColor: 'transparent',
    color: 'var(--text-secondary)',
    fontSize: 'var(--font-size-xs)',
    cursor: 'pointer',
    whiteSpace: 'nowrap',
  },
  maskedKey: {
    color: 'var(--accent)',
    fontSize: 'var(--font-size-xs)',
    fontFamily: 'var(--font-mono)',
    marginTop: '2px',
  },
  buttonRow: {
    display: 'flex',
    gap: 'var(--space-2)',
  },
  testButton: {
    padding: '8px 16px',
    borderRadius: 'var(--radius-sm)',
    border: '1px solid var(--border)',
    backgroundColor: 'var(--input-bg)',
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-sm)',
    fontWeight: 500,
    cursor: 'pointer',
    transition: 'background-color var(--motion-fast)',
  },
  successMessage: {
    color: 'var(--success)',
    fontSize: 'var(--font-size-sm)',
    padding: '6px 10px',
    borderRadius: 'var(--radius-xs)',
    border: '1px solid var(--border)',
  },
  errorMessage: {
    color: 'var(--error)',
    fontSize: 'var(--font-size-sm)',
    padding: '6px 10px',
    borderRadius: 'var(--radius-xs)',
    border: '1px solid var(--border)',
  },
  toggleRow: {
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'space-between',
    gap: 'var(--space-3)',
    padding: 'var(--space-2) 0',
  },
  toggleRowText: {
    display: 'flex',
    flexDirection: 'column',
    gap: '2px',
    minWidth: 0,
    flex: 1,
  },
  toggleRowTitle: {
    fontSize: 'var(--font-size-md)',
    color: 'var(--text-primary)',
    fontWeight: 500,
  },
  toggleRowHint: {
    fontSize: 'var(--font-size-xs)',
    color: 'var(--text-muted)',
  },
  switchButton: {
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    padding: 0,
    background: 'transparent',
    border: 'none',
    cursor: 'pointer',
    color: 'var(--accent)',
  },
  keybindingList: {
    display: 'flex',
    flexDirection: 'column',
  },
  keybindingHeaderRow: {
    display: 'grid',
    gridTemplateColumns: '64px 84px 1fr',
    gap: 'var(--space-2)',
    alignItems: 'center',
    padding: 'var(--space-1) 0',
    fontSize: 'var(--font-size-xs)',
    color: 'var(--text-muted)',
    textTransform: 'uppercase',
    letterSpacing: '0.04em',
    fontWeight: 600,
    borderBottom: '1px solid var(--border)',
  },
  keybindingHeaderCell: {},
  keybindingHeaderDescription: {},
  keybindingItem: {
    display: 'grid',
    gridTemplateColumns: '64px 84px 1fr',
    gap: 'var(--space-2)',
    alignItems: 'center',
    padding: 'var(--space-2) 0',
    borderBottom: '1px solid var(--border)',
  },
  key: {
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    padding: '2px 6px',
    borderRadius: 'var(--radius-xs)',
    border: '1px solid var(--border)',
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-xs)',
    fontFamily: 'var(--font-mono)',
    fontWeight: 500,
    whiteSpace: 'nowrap',
    overflow: 'hidden',
    textOverflow: 'ellipsis',
  },
  keyGlobal: {
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    padding: '2px 6px',
    borderRadius: 'var(--radius-xs)',
    border: '1px solid var(--border)',
    color: 'var(--text-secondary)',
    fontSize: 'var(--font-size-xs)',
    fontFamily: 'var(--font-mono)',
    fontWeight: 500,
    whiteSpace: 'nowrap',
    overflow: 'hidden',
    textOverflow: 'ellipsis',
  },
  keyDescription: {
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-sm)',
  },
  checkboxLabel: {
    display: 'flex',
    alignItems: 'center',
    gap: 'var(--space-2)',
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-sm)',
    cursor: 'pointer',
  },
  checkbox: {
    width: '16px',
    height: '16px',
    cursor: 'pointer',
  },
  footer: {
    display: 'flex',
    justifyContent: 'flex-end',
    gap: 'var(--space-2)',
    padding: 'var(--space-3) var(--space-4)',
    borderTop: '1px solid var(--border)',
    flexShrink: 0,
  },
  cancelButton: {
    padding: '8px 14px',
    borderRadius: 'var(--radius-sm)',
    border: '1px solid var(--border)',
    backgroundColor: 'transparent',
    color: 'var(--text-secondary)',
    fontSize: 'var(--font-size-sm)',
    fontWeight: 500,
    cursor: 'pointer',
    transition: 'border-color var(--motion-fast)',
  },
  saveButton: {
    padding: '8px 16px',
    borderRadius: 'var(--radius-sm)',
    border: '1px solid var(--border)',
    backgroundColor: 'var(--input-bg)',
    color: 'var(--text-primary)',
    fontSize: 'var(--font-size-sm)',
    fontWeight: 500,
    cursor: 'pointer',
    transition: 'background-color var(--motion-fast)',
  },
};

export default SettingsPanel;
