import { useState, useRef, useEffect } from 'react';
import { invoke } from '@tauri-apps/api/core';
import { analyzeSentence } from '../lib/llm/api';
import type { SubtitleCue } from '../lib/subtitle/types';

/**
 * Hybrid Native subtitle (ADR-0002): when a Clip has only a Target track, the
 * Native view is LLM-generated per line and cached. This hook fills a
 * `targetText → nativeText` map **lazily** for the active line only (so we
 * never translate the whole clip up front), and persists each result in the
 * `llm_cache` table keyed by a `native:<text>` hash.
 *
 * Pass `enabled = false` (e.g. a real Native track exists, or the mode doesn't
 * need it) to keep it dormant.
 */
export function useNativeTranslation({
  activeCue,
  enabled,
}: {
  activeCue: SubtitleCue | null;
  enabled: boolean;
}): Map<string, string> {
  const [map, setMap] = useState<Map<string, string>>(new Map());
  const inflightRef = useRef<Set<string>>(new Set());

  useEffect(() => {
    if (!enabled || !activeCue) return;
    const text = activeCue.text.trim();
    if (!text || map.has(text) || inflightRef.current.has(text)) return;

    inflightRef.current.add(text);
    const hash = `native:${text}`;

    const store = (native: string) =>
      setMap((prev) => {
        const next = new Map(prev);
        next.set(text, native);
        return next;
      });

    (async () => {
      try {
        const cached = await invoke<{ llm_response_json: string } | null>('get_llm_cache', {
          subtitleTextHash: hash,
        });
        if (cached) {
          store(JSON.parse(cached.llm_response_json) as string);
          return;
        }
      } catch (err) {
        console.error('Native translation cache read failed:', err);
      }

      try {
        const res = await analyzeSentence(text, []);
        const native = res.translation ?? '';
        if (native) {
          store(native);
          invoke('set_llm_cache', {
            subtitleTextHash: hash,
            llmResponseJson: JSON.stringify(native),
          }).catch((err) => console.error('Native translation cache write failed:', err));
        }
      } catch (err) {
        console.error('Native translation failed:', err);
      } finally {
        inflightRef.current.delete(text);
      }
    })();
  }, [enabled, activeCue, map]);

  return map;
}
