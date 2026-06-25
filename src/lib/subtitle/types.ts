/**
 * Subtitle format types supported by the parser.
 */
export type SubtitleFormat = 'srt' | 'ass';

/**
 * The role a subtitle track plays for a Clip in the 100LS flow:
 * - `target`: the language being learned (the word-segmented, clickable track)
 * - `native`: the learner's own language, for Step-2 plot comprehension
 */
export type SubtitleRole = 'native' | 'target';

/**
 * A subtitle track attached to a Clip. The Native track may be `isGenerated`
 * (produced by the LLM) when only a Target file was imported.
 */
export interface SubtitleTrack {
  id: number;
  videoId: number;
  format: string;
  language: string | null;
  role: SubtitleRole | null;
  isGenerated: boolean;
  cues: SubtitleCue[];
}

/**
 * A single subtitle cue representing one timed text entry.
 */
export interface SubtitleCue {
  /** Unique identifier (SRT sequence number or ASS ID) */
  id: string;
  /** Start time in seconds */
  startTime: number;
  /** End time in seconds */
  endTime: number;
  /** Cleaned text with HTML tags stripped */
  text: string;
  /** Original text with HTML/formatting tags preserved */
  originalText: string;
}