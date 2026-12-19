//! Word segmentation for click-to-lookup: split a cue's text into the tokens
//! a learner can tap in any native shell, so the same word yields the same
//! lookup on macOS, iOS, and Android.
//!
//! The rules, in order:
//!
//! - **Latin words** — runs of letters/digits (incl. accented Latin, Cyrillic,
//!   Greek), with the desktop's exact merges preserved: English contractions
//!   (`don't`, `I'm`, `we're`, `it's`, `I've`, `I'll`, `I'd`), hyphen chains
//!   (`well-known`, `state-of-the-art`), and decimals (`3.14`, never
//!   `Hello.`).
//! - **CJK** — each **Han** ideograph is its own token; **Hiragana**,
//!   **Katakana**, and **Hangul** runs join into one token per run (matching
//!   how the ICU word-break root rules the desktop's `Intl.Segmenter` fell
//!   back to for kana and Hangul: `こんにちは`, `ラーメン`, `한국어를`).
//!   This is deterministic script-run segmentation — not a dictionary
//!   segmentation — accepted deliberately so all shells share one exact
//!   behavior with zero ICU dependency.
//! - **Punctuation** — every punctuation mark is its own token, both ASCII
//!   (`,.!?:;()` …) and CJK (`、。「」！？` …).
//! - **Whitespace** — skipped; **other symbols** (emoji, ©, …) are single
//!   word-like tokens.
//!
//! [`WordToken`] indices are in **UTF-16 code units** — the same index space
//! as the desktop's TypeScript segmenter and the native `NSString` /
//! Kotlin `String` click offsets the shells measure against.

use super::types::WordToken;

/// Suffixes that make a word an English contraction (case-insensitive).
const CONTRACTION_SUFFIXES: [&str; 7] = ["n't", "'m", "'re", "'s", "'ve", "'ll", "'d"];

/// The ASCII punctuation marks the desktop treated as standalone tokens.
const ASCII_PUNCTUATION: &str = ",.!:;?()[]{}\"'`—–-/\\&*%$#@+=<>|~^";

/// Check if a word is an English contraction: it contains an apostrophe and
/// ends with a known contraction suffix (`don't`, `I'm`, `we're`, `it's`).
pub fn is_contraction(word: &str) -> bool {
    if !word.contains('\'') {
        return false;
    }
    let lower = word.to_lowercase();
    CONTRACTION_SUFFIXES.iter().any(|suffix| lower.ends_with(suffix))
}

/// Check whether a single character is a standalone punctuation token.
/// CJK punctuation (`、。！？「」` …) included; ASCII letters/digits excluded.
pub fn is_punctuation(ch: char) -> bool {
    is_ascii_punct(ch) || is_cjk_punct(ch)
}

fn is_ascii_punct(ch: char) -> bool {
    ch.is_ascii() && ASCII_PUNCTUATION.contains(ch)
}

/// The CJK punctuation families: `、。「」` (U+3001..U+303F except the
/// ideographic space), fullwidth forms (`！？：；（），`), and ellipses.
fn is_cjk_punct(ch: char) -> bool {
    matches!(ch,
        '\u{3001}'..='\u{3017}'      // 、。〃〈〉《》「」『』【】
        | '\u{3018}'..='\u{303F}'    // 〖〗 etc.
        | '\u{FF01}' | '\u{FF05}'    // ！ ％
        | '\u{FF08}' | '\u{FF09}'    // （ ）
        | '\u{FF0C}' | '\u{FF0E}'    // ， ．
        | '\u{FF1A}' | '\u{FF1B}'    // ： ；
        | '\u{FF1F}'                  // ？
        | '\u{30FB}'                  // ・ katakana middle dot
        | '\u{2025}' | '\u{2026}'    // ‥ …
    )
}

fn is_whitespace(ch: char) -> bool {
    ch.is_whitespace() // covers ' ', \t, \n, \r, and U+3000 ideographic space
}

/// The script class a character's token-run belongs to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Script {
    /// ASCII + other letters/digits (Latin, Cyrillic, Greek, …).
    Latin,
    Hiragana,
    Katakana,
    Hangul,
    /// Han ideographs: one token per character.
    Han,
    /// Punctuation marks: one token per character.
    Punct,
    /// Everything else (emoji, symbols): one token per character.
    Other,
}

fn script_of(ch: char) -> Script {
    if is_whitespace(ch) {
        // Whitespace never forms tokens; callers skip it up front.
        return Script::Other;
    }
    if is_ascii_punct(ch) || is_cjk_punct(ch) {
        return Script::Punct;
    }
    if is_han(ch) {
        return Script::Han;
    }
    if is_hiragana(ch) {
        return Script::Hiragana;
    }
    if is_katakana(ch) {
        return Script::Katakana;
    }
    if is_hangul(ch) {
        return Script::Hangul;
    }
    if ch.is_alphanumeric() {
        return Script::Latin;
    }
    Script::Other
}

fn is_han(ch: char) -> bool {
    matches!(ch,
        '\u{3400}'..='\u{4DBF}'   // CJK Extension A
        | '\u{4E00}'..='\u{9FFF}' // CJK Unified
        | '\u{F900}'..='\u{FAFF}' // Compatibility Ideographs
        | '\u{20000}'..='\u{2FA1F}' // Extensions B..F
    )
}

fn is_hiragana(ch: char) -> bool {
    matches!(ch,
        '\u{3041}'..='\u{3096}'
        | '\u{309D}'..='\u{309E}' // iteration marks
    )
}

fn is_katakana(ch: char) -> bool {
    matches!(ch,
        '\u{30A1}'..='\u{30FA}'
        | '\u{30FC}' // ー prolonged sound mark (らーめん / ラーメン)
        | '\u{30FD}'..='\u{30FE}'
        | '\u{31F0}'..='\u{31FF}'
        | '\u{FF66}'..='\u{FF9D}' // halfwidth forms
    )
}

fn is_hangul(ch: char) -> bool {
    matches!(ch,
        '\u{1100}'..='\u{11FF}'   // Jamo
        | '\u{3130}'..='\u{318F}' // Compatibility Jamo
        | '\u{AC00}'..='\u{D7A3}' // Syllables
    )
}

/// Whether `ch` continues a Latin word run under the desktop's merge rules
/// (contractions, hyphens, decimals).
fn is_digit(ch: char) -> bool {
    ch.is_ascii_digit()
}

fn all_digits(word: &str) -> bool {
    !word.is_empty() && word.chars().all(is_digit)
}

/// Segment `text` into clickable word/punctuation tokens. Deterministic —
/// same input, same tokens, on every platform.
pub fn segment_words(text: &str) -> Vec<WordToken> {
    let chars: Vec<char> = text.chars().collect();
    let mut tokens: Vec<WordToken> = Vec::new();
    let mut i = 0usize;
    let mut offset: u32 = 0; // UTF-16 code units consumed so far.

    while i < chars.len() {
        let ch = chars[i];
        if is_whitespace(ch) {
            offset += ch.len_utf16() as u32;
            i += 1;
            continue;
        }

        let start = offset;
        offset += ch.len_utf16() as u32;
        let class = script_of(ch);

        let (word, end_i) = match class {
            Script::Latin => {
                // The desktop's merge loop: contractions, hyphens, decimals.
                let mut word = String::new();
                word.push(ch);
                let mut j = i + 1;
                while j < chars.len() {
                    let next = chars[j];
                    if is_whitespace(next) {
                        break;
                    }
                    let continues = match next {
                        '\'' | '-' => {
                            j + 1 < chars.len() && script_of(chars[j + 1]) == Script::Latin
                        }
                        '.' => all_digits(&word) && j + 1 < chars.len() && is_digit(chars[j + 1]),
                        _ => script_of(next) == Script::Latin,
                    };
                    if !continues {
                        break;
                    }
                    word.push(next);
                    offset += next.len_utf16() as u32;
                    j += 1;
                }
                (word, j)
            }
            Script::Hiragana | Script::Katakana | Script::Hangul => {
                // Script runs: こんにちは, ラーメン, 한국어를 each one token.
                let mut word = String::new();
                word.push(ch);
                let mut j = i + 1;
                while j < chars.len() {
                    let next = chars[j];
                    if is_whitespace(next) || script_of(next) != class {
                        break;
                    }
                    word.push(next);
                    offset += next.len_utf16() as u32;
                    j += 1;
                }
                (word, j)
            }
            // Han ideographs, punctuation, and other symbols: one token per
            // character.
            _ => (ch.to_string(), i + 1),
        };

        tokens.push(WordToken {
            word,
            is_punctuation: class == Script::Punct,
            start_index: start,
            end_index: offset,
        });
        i = end_i;
    }

    tokens
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(text: &str) -> Vec<String> {
        segment_words(text).into_iter().map(|t| t.word).collect()
    }

    // ===================== isContraction =====================

    #[test]
    fn identifies_nt_contractions() {
        for word in [
            "don't", "can't", "won't", "isn't", "aren't", "wasn't", "weren't", "hasn't",
            "haven't", "hadn't", "doesn't", "didn't", "couldn't", "wouldn't", "shouldn't",
            "mustn't",
        ] {
            assert!(is_contraction(word), "{word} should be a contraction");
        }
    }

    #[test]
    fn identifies_m_re_s_ve_ll_d_contractions() {
        assert!(is_contraction("I'm"));
        assert!(is_contraction("we're"));
        assert!(is_contraction("they're"));
        assert!(is_contraction("you're"));
        assert!(is_contraction("it's"));
        assert!(is_contraction("that's"));
        assert!(is_contraction("he's"));
        assert!(is_contraction("she's"));
        assert!(is_contraction("I've"));
        assert!(is_contraction("I'll"));
        assert!(is_contraction("I'd"));
        assert!(is_contraction("we've"));
        assert!(is_contraction("they'll"));
        assert!(is_contraction("you'd"));
    }

    #[test]
    fn returns_false_for_non_contractions() {
        assert!(!is_contraction("hello"));
        assert!(!is_contraction("world"));
        assert!(!is_contraction(""));
        assert!(!is_contraction("cats'"));
    }

    #[test]
    fn is_case_insensitive() {
        assert!(is_contraction("DON'T"));
        assert!(is_contraction("I'M"));
        assert!(is_contraction("We'Re"));
    }

    // ===================== isPunctuation =====================

    #[test]
    fn identifies_common_punctuation() {
        for ch in [',', '.', '!', '?', ':', ';', '(', ')', '"', '\''] {
            assert!(is_punctuation(ch), "{ch} should be punctuation");
        }
    }

    #[test]
    fn identifies_cjk_punctuation() {
        for ch in ['、', '。', '「', '」', '！', '？', '，'] {
            assert!(is_punctuation(ch), "{ch} should be punctuation");
        }
    }

    #[test]
    fn returns_false_for_letters_digits_cjk() {
        assert!(!is_punctuation('a'));
        assert!(!is_punctuation('Z'));
        assert!(!is_punctuation('0'));
        assert!(!is_punctuation('9'));
        assert!(!is_punctuation('今'));
        assert!(!is_punctuation('は'));
    }

    // ===================== basic segmentation =====================

    #[test]
    fn splits_hello_world_into_two_words() {
        let result = segment_words("Hello world");
        assert_eq!(result.len(), 2);
        assert_eq!(
            result[0],
            WordToken {
                word: "Hello".to_string(),
                is_punctuation: false,
                start_index: 0,
                end_index: 5,
            }
        );
        assert_eq!(
            result[1],
            WordToken {
                word: "world".to_string(),
                is_punctuation: false,
                start_index: 6,
                end_index: 11,
            }
        );
    }

    #[test]
    fn splits_multiple_words_separated_by_spaces() {
        let result = segment_words("one two three");
        assert_eq!(result.len(), 3);
        assert_eq!(words("one two three"), ["one", "two", "three"]);
        assert!(result.iter().all(|s| !s.is_punctuation));
    }

    // ===================== contractions =====================

    #[test]
    fn treats_contractions_as_single_words() {
        for word in ["don't", "I'm", "can't", "won't", "they're", "it's"] {
            let result = segment_words(word);
            assert_eq!(result.len(), 1, "{word} should be one token");
            assert_eq!(result[0].word, word);
            assert!(!result[0].is_punctuation);
        }
    }

    #[test]
    fn handles_contractions_in_a_sentence() {
        assert_eq!(words("I don't know"), ["I", "don't", "know"]);
    }

    #[test]
    fn preserves_case_in_contractions() {
        assert_eq!(words("I'M happy"), ["I'M", "happy"]);
    }

    // ===================== punctuation separation =====================

    #[test]
    fn separates_comma_from_word() {
        let result = segment_words("Hello, world!");
        assert_eq!(result.len(), 4);
        assert_eq!(result[0].word, "Hello");
        assert_eq!(
            result[1],
            WordToken {
                word: ",".to_string(),
                is_punctuation: true,
                start_index: 5,
                end_index: 6,
            }
        );
        assert_eq!(result[2].word, "world");
        assert_eq!(
            result[3],
            WordToken {
                word: "!".to_string(),
                is_punctuation: true,
                start_index: 12,
                end_index: 13,
            }
        );
    }

    #[test]
    fn separates_period_from_word() {
        let result = segment_words("Hello.");
        assert_eq!(result.len(), 2);
        assert_eq!(result[0].word, "Hello");
        assert!(!result[0].is_punctuation);
        assert_eq!(result[1].word, ".");
        assert!(result[1].is_punctuation);
    }

    #[test]
    fn handles_multiple_punctuation_marks() {
        let result = words("What?!");
        assert!(result.contains(&"What".to_string()));
        assert!(result.contains(&"?".to_string()));
        assert!(result.contains(&"!".to_string()));
    }

    #[test]
    fn handles_parentheses() {
        let result = words("(hello)");
        assert!(result.contains(&"(".to_string()));
        assert!(result.contains(&"hello".to_string()));
        assert!(result.contains(&")".to_string()));
    }

    #[test]
    fn handles_colon_and_semicolon() {
        let result = words("yes: no; maybe");
        assert!(result.contains(&":".to_string()));
        assert!(result.contains(&";".to_string()));
    }

    #[test]
    fn handles_consecutive_punctuation() {
        let result = segment_words("...");
        assert_eq!(result.len(), 3);
        assert!(result.iter().all(|s| s.is_punctuation));
    }

    // ===================== numbers =====================

    #[test]
    fn treats_numbers_as_single_words() {
        for text in ["123", "3.14", "0.5"] {
            let result = segment_words(text);
            assert_eq!(result.len(), 1, "{text} should be one token");
            assert_eq!(result[0].word, text);
            assert!(!result[0].is_punctuation);
        }
    }

    #[test]
    fn separates_period_after_word_from_decimal_in_number() {
        let result = segment_words("The value is 3.14.");
        let words_out = result.iter().map(|t| t.word.as_str()).collect::<Vec<_>>();
        let decimal_idx = words_out.iter().position(|w| *w == "3.14").unwrap();
        assert_eq!(words_out[decimal_idx + 1], ".");
        assert!(result[decimal_idx + 1].is_punctuation);
    }

    // ===================== hyphenated words =====================

    #[test]
    fn treats_hyphenated_words_as_single_words() {
        for text in ["well-known", "state-of-the-art"] {
            let result = segment_words(text);
            assert_eq!(result.len(), 1, "{text} should be one token");
            assert_eq!(result[0].word, text);
        }
        assert_eq!(words("a well-known fact"), ["a", "well-known", "fact"]);
    }

    // ===================== empty and whitespace =====================

    #[test]
    fn returns_empty_for_empty_and_whitespace_only_strings() {
        assert!(segment_words("").is_empty());
        assert!(segment_words("   ").is_empty());
        assert!(segment_words("\t\n").is_empty());
        assert!(segment_words(" \t \n ").is_empty());
        // Ideographic space too.
        assert!(segment_words("　").is_empty());
    }

    // ===================== case preservation =====================

    #[test]
    fn preserves_original_case() {
        assert_eq!(words("HeLLo WoRLD"), ["HeLLo", "WoRLD"]);
    }

    // ===================== index tracking =====================

    #[test]
    fn tracks_correct_indices() {
        let result = segment_words("ab cd");
        assert_eq!(result[0].start_index, 0);
        assert_eq!(result[0].end_index, 2);
        assert_eq!(result[1].start_index, 3);
        assert_eq!(result[1].end_index, 5);
    }

    #[test]
    fn tracks_indices_with_punctuation() {
        let result = segment_words("a, b");
        assert_eq!(result[0], WordToken {
            word: "a".to_string(),
            is_punctuation: false,
            start_index: 0,
            end_index: 1,
        });
        assert_eq!(result[1], WordToken {
            word: ",".to_string(),
            is_punctuation: true,
            start_index: 1,
            end_index: 2,
        });
        assert_eq!(result[2], WordToken {
            word: "b".to_string(),
            is_punctuation: false,
            start_index: 3,
            end_index: 4,
        });
    }

    #[test]
    fn tracks_indices_for_contractions() {
        let result = segment_words("it's");
        assert_eq!(result[0].start_index, 0);
        assert_eq!(result[0].end_index, 4);
    }

    // ===================== CJK =====================

    #[test]
    fn hiragana_runs_form_one_token() {
        // こんにちは is one clickable token (matches ICU run behavior).
        let result = segment_words("こんにちは");
        assert_eq!(result.len(), 1);
        assert_eq!(result[0].word, "こんにちは");
        assert!(!result[0].is_punctuation);
    }

    #[test]
    fn katakana_runs_form_one_token() {
        assert_eq!(words("ラーメン"), ["ラーメン"]);
    }

    #[test]
    fn hangul_runs_form_one_token() {
        // 한국어를 one token, matching ICU's ALetter joining for Hangul.
        assert_eq!(words("한국어를 배웁니다"), ["한국어를", "배웁니다"]);
    }

    #[test]
    fn han_ideographs_are_one_token_each() {
        let result = segment_words("世界");
        assert_eq!(result.len(), 2);
        assert_eq!(result[0].word, "世");
        assert_eq!(result[1].word, "界");
    }

    #[test]
    fn han_breaks_runs_but_kana_continue() {
        // 今 | 日 | は — Han one-each, then the hiragana joins.
        assert_eq!(words("今日は"), ["今", "日", "は"]);
    }

    #[test]
    fn mixed_script_boundaries_break() {
        assert_eq!(words("今日はFridayです"), ["今", "日", "は", "Friday", "です"]);
    }

    #[test]
    fn cjk_punctuation_is_its_own_token() {
        let result = segment_words("「こんにちは」と言った。");
        let marks: Vec<&WordToken> = result.iter().filter(|t| t.is_punctuation).collect();
        assert_eq!(marks.len(), 3); // 「 】, and 。 — nothing else
        assert!(result.iter().any(|t| t.word == "と" && !t.is_punctuation));
    }

    #[test]
    fn utf16_indices_are_counted_not_bytes() {
        let result = segment_words("こんにちは、");
        // 5 kana chars = 5 UTF-16 units, then the ideographic comma.
        assert_eq!(result.len(), 2);
        assert_eq!(result[0].start_index, 0);
        assert_eq!(result[0].end_index, 5);
        assert_eq!(result[1].start_index, 5);
        assert_eq!(result[1].end_index, 6);
    }

    #[test]
    fn non_bmp_symbols_count_two_utf16_units() {
        let result = segment_words("🎬!");
        assert_eq!(result.len(), 2);
        assert_eq!(result[0].start_index, 0);
        assert_eq!(result[0].end_index, 2); // emoji = surrogate pair
        assert!(!result[0].is_punctuation);
        assert_eq!(result[1].word, "!");
        assert!(result[1].is_punctuation);
    }

    // ===================== edge cases =====================

    #[test]
    fn handles_single_character() {
        let result = segment_words("a");
        assert_eq!(result.len(), 1);
        assert_eq!(result[0].word, "a");
    }

    #[test]
    fn handles_single_punctuation() {
        let result = segment_words("!");
        assert_eq!(result.len(), 1);
        assert_eq!(result[0].word, "!");
        assert!(result[0].is_punctuation);
    }

    #[test]
    fn handles_very_long_text() {
        let text = "word ".repeat(1000);
        let result = segment_words(&text);
        assert_eq!(result.len(), 1000);
        assert!(result.iter().all(|s| s.word == "word"));
    }

    #[test]
    fn handles_special_characters() {
        let result = words("hello@world");
        assert!(result.contains(&"hello".to_string()));
        assert!(result.contains(&"@".to_string()));
        assert!(result.contains(&"world".to_string()));
    }

    #[test]
    fn handles_accented_latin() {
        assert_eq!(words("ich bin müde, naïve café"), [
            "ich", "bin", "müde", ",", "naïve", "café"
        ]);
    }

    #[test]
    fn full_subtitle_line_with_mixed_scripts() {
        assert_eq!(words("Hello, don't 3.14 well-known 🎬!"), [
            "Hello", ",", "don't", "3.14", "well-known", "🎬", "!"
        ]);
    }
}
