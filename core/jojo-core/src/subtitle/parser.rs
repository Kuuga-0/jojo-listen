//! Subtitle file parsing: SRT, ASS/SSA, and WebVTT into [`SubtitleCue`]s.
//!
//! A byte-for-byte behavior port of the desktop's `src/lib/subtitle/parser.ts`
//! (the same malformed-input tolerance, the same tag stripping, the same
//! `id`/`text`/`original_text` semantics), plus a WebVTT parser in the same
//! spirit. The unit tests below mirror the original Vitest suites one for one.

use super::types::{SubtitleCue, SubtitleFormat};

/// Remove a UTF-8 BOM from the start of the content, if present.
pub fn strip_bom(content: &str) -> &str {
    match content.strip_prefix('\u{feff}') {
        Some(rest) => rest,
        None => content,
    }
}

/// Strip HTML-ish tags (`<i>`, `<font color=...>`, `<br/>`, …) from text.
/// A `<` with no closing `>` is left untouched, exactly like the original.
pub fn strip_html_tags(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(open) = rest.find('<') {
        let after = &rest[open..];
        if let Some(close) = after.find('>') {
            out.push_str(&rest[..open]);
            rest = &after[close + 1..];
        } else {
            break;
        }
    }
    out.push_str(rest);
    out
}

/// Parse an SRT timestamp (`00:02:17,440` or with a `.` separator).
/// `None` for anything malformed — the caller skips the cue.
pub fn parse_srt_time(time_str: &str) -> Option<f64> {
    let s = time_str.trim();
    let bytes = s.as_bytes();
    // ^(\d{2}):(\d{2}):(\d{2})[,.](\d{3})$
    if bytes.len() != 12 {
        return None;
    }
    let sep = bytes[8];
    if bytes[2] != b':' || bytes[5] != b':' || (sep != b',' && sep != b'.') {
        return None;
    }
    let two_digits = |a: usize| -> Option<u32> {
        let b0 = bytes[a];
        let b1 = bytes[a + 1];
        if !b0.is_ascii_digit() || !b1.is_ascii_digit() {
            return None;
        }
        Some((b0 - b'0') as u32 * 10 + (b1 - b'0') as u32)
    };
    let one_digit = |a: usize| -> Option<u32> {
        let b = bytes[a];
        if !b.is_ascii_digit() {
            return None;
        }
        Some((b - b'0') as u32)
    };
    let hours = two_digits(0)?;
    let minutes = two_digits(3)?;
    let seconds = two_digits(6)?;
    let millis = one_digit(9)? * 100 + one_digit(10)? * 10 + one_digit(11)?;
    Some(hours as f64 * 3600.0 + minutes as f64 * 60.0 + seconds as f64 + millis as f64 / 1000.0)
}

/// Parse an ASS timestamp (`0:02:17.44` — hours unbounded, centiseconds).
pub fn parse_ass_time(time_str: &str) -> Option<f64> {
    let s = time_str.trim();
    // ^(\d+):(\d{2}):(\d{2})\.(\d{2})$
    let (h_part, rest) = s.split_once(':')?;
    let (m_part, rest) = rest.split_once(':')?;
    let (sec_part, cs_part) = rest.split_once('.')?;
    if h_part.is_empty() || !h_part.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let two_digits = |p: &str| -> Option<u32> {
        let b = p.as_bytes();
        if b.len() != 2 || !b[0].is_ascii_digit() || !b[1].is_ascii_digit() {
            return None;
        }
        Some((b[0] - b'0') as u32 * 10 + (b[1] - b'0') as u32)
    };
    let hours: f64 = h_part.parse::<f64>().ok()?;
    let minutes = two_digits(m_part)?;
    let seconds = two_digits(sec_part)?;
    let centis = two_digits(cs_part)?;
    Some(hours * 3600.0 + minutes as f64 * 60.0 + seconds as f64 + centis as f64 / 100.0)
}

/// Parse a WebVTT timestamp: `mm:ss.mmm` or `hh:mm:ss.mmm`.
pub fn parse_vtt_time(time_str: &str) -> Option<f64> {
    let s = time_str.trim();
    let parts: Vec<&str> = s.split(':').collect();
    let (h, m, rest) = match parts.as_slice() {
        [m, rest] => (0.0, m, rest),
        [h, m, rest] => (h.parse::<f64>().ok()?, m, rest),
        _ => return None,
    };
    let (sec, ms) = rest.split_once('.')?;
    let m: f64 = m.parse().ok()?;
    let sec: f64 = sec.parse().ok()?;
    // VTT milliseconds are exactly three digits.
    if ms.len() != 3 || !ms.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let ms: f64 = ms.parse().ok()?;
    Some(h * 3600.0 + m * 60.0 + sec + ms / 1000.0)
}

/// Format seconds as an SRT timestamp (`00:02:17,440`). Round, not truncate:
/// 137.44 → `00:02:17,440` exactly like the original's Math.round.
pub fn format_time(seconds: f64) -> String {
    let secs = seconds.max(0.0);
    let h = (secs / 3600.0).floor() as u64;
    let m = ((secs - h as f64 * 3600.0) / 60.0).floor() as u64;
    let s = secs - h as f64 * 3600.0 - m as f64 * 60.0;
    let whole_s = s.floor() as u64;
    let ms = ((s - s.floor()) * 1000.0).round() as u64;
    let (whole_s, ms) = if ms >= 1000 { (whole_s + 1, 0) } else { (whole_s, ms) };
    format!("{h:02}:{m:02}:{whole_s:02},{ms:03}")
}

/// Strip ASS override blocks (`{\b1}`) and map `\N`/`\n`/`\h` line breaks,
/// trimming the result — the ASS counterpart of `strip_html_tags`.
fn strip_ass_formatting(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(open) = rest.find('{') {
        let after = &rest[open..];
        if let Some(close) = after.find('}') {
            // Only `{\...}` override blocks — a bare `{` with no `}` stays.
            if after.starts_with("{\\") {
                out.push_str(&rest[..open]);
                rest = &after[close + 1..];
                continue;
            }
            out.push_str(&rest[..open + 1]);
            rest = &after[1..];
        } else {
            break;
        }
    }
    out.push_str(rest);

    // `\N` → newline, `\n` and `\h` → space.
    let mut mapped = String::with_capacity(out.len());
    let mut chars = out.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\\' {
            match chars.peek() {
                Some('N') => {
                    chars.next();
                    mapped.push('\n');
                }
                Some('n') | Some('h') => {
                    chars.next();
                    mapped.push(' ');
                }
                Some(_) => mapped.push(c),
                None => mapped.push(c),
            }
        } else {
            mapped.push(c);
        }
    }
    mapped.trim().to_string()
}

/// Normalize line endings to `\n` (CRLF and lone CR both).
fn normalize_newlines(content: &str) -> String {
    if content.contains('\r') {
        content.replace("\r\n", "\n").replace('\r', "\n")
    } else {
        content.to_string()
    }
}

/// Parse an SRT file into cues. Malformed blocks are skipped silently, never
/// fatal — a subtitle file in the wild is never fully clean.
pub fn parse_srt(content: &str) -> Vec<SubtitleCue> {
    let cleaned = strip_bom(content);
    let normalized = normalize_newlines(cleaned);
    let mut cues: Vec<SubtitleCue> = Vec::new();

    for block in normalized.split("\n\n") {
        // Skip empty separators from leading/trailing blank lines.
        if block.trim().is_empty() {
            continue;
        }
        let lines: Vec<&str> = block.trim().split('\n').collect();
        if lines.len() < 2 {
            continue;
        }

        let time_line_idx = lines.iter().position(|l| l.contains("-->"));
        let Some(time_line_idx) = time_line_idx else {
            continue;
        };

        let id = if time_line_idx > 0 {
            lines[time_line_idx - 1].trim().to_string()
        } else {
            (cues.len() + 1).to_string()
        };

        let time_parts: Vec<&str> = lines[time_line_idx].split("-->").collect();
        if time_parts.len() != 2 {
            continue;
        }
        let Some(start_time) = parse_srt_time(time_parts[0]) else {
            continue;
        };
        let Some(end_time) = parse_srt_time(time_parts[1]) else {
            continue;
        };
        if start_time >= end_time {
            continue;
        }

        let original_text = lines[time_line_idx + 1..]
            .join("\n")
            .trim()
            .to_string();
        let text = strip_html_tags(&original_text).replace('\n', " ");
        if text.is_empty() {
            continue;
        }

        cues.push(SubtitleCue {
            id,
            start_time,
            end_time,
            text,
            original_text,
        });
    }

    cues
}

/// Parse an ASS/SSA file: dialogue lines inside `[Events]`, honoring the
/// section's `Format:` field order. Commas inside the text field are kept
/// (only the first N-1 fields split; the text field re-joins).
pub fn parse_ass(content: &str) -> Vec<SubtitleCue> {
    let cleaned = strip_bom(content);
    let normalized = normalize_newlines(cleaned);
    let mut cues: Vec<SubtitleCue> = Vec::new();

    let mut in_events = false;
    let mut format_fields: Vec<String> = Vec::new();

    for line in normalized.split('\n') {
        let trimmed = line.trim();
        if trimmed.starts_with('[') {
            in_events = trimmed.to_ascii_lowercase() == "[events]";
            format_fields.clear();
            continue;
        }

        let lower = trimmed.to_ascii_lowercase();
        if in_events && lower.starts_with("format:") {
            format_fields = trimmed["format:".len()..]
                .split(',')
                .map(|f| f.trim().to_ascii_lowercase())
                .collect();
            continue;
        }

        if in_events && lower.starts_with("dialogue:") {
            if format_fields.is_empty() {
                continue;
            }
            let dialogue = &trimmed["dialogue:".len()..];
            let all_fields: Vec<&str> = dialogue.split(',').collect();
            if all_fields.len() < format_fields.len() {
                continue;
            }

            // Every field except the last splits strictly; the last (text)
            // re-joins the remainder so commas survive.
            let mut field_map = std::collections::HashMap::new();
            for (i, name) in format_fields[..format_fields.len() - 1]
                .iter()
                .enumerate()
            {
                field_map.insert(name.clone(), all_fields[i].trim().to_string());
            }
            let text_idx = format_fields.len() - 1;
            field_map.insert(
                format_fields[text_idx].clone(),
                all_fields[text_idx..].join(",").trim().to_string(),
            );

            let Some(start_time) = parse_ass_time(field_map.get("start").map(String::as_str).unwrap_or("")) else {
                continue;
            };
            let Some(end_time) = parse_ass_time(field_map.get("end").map(String::as_str).unwrap_or("")) else {
                continue;
            };
            if start_time >= end_time {
                continue;
            }

            let raw_text = field_map.get("text").map(String::as_str).unwrap_or("");
            let original_text = strip_ass_formatting(raw_text);
            let text = strip_html_tags(&original_text).replace('\n', " ");
            if text.is_empty() {
                continue;
            }

            let id = field_map
                .get("layer")
                .cloned()
                .unwrap_or_else(|| (cues.len() + 1).to_string());

            cues.push(SubtitleCue {
                id,
                start_time,
                end_time,
                text,
                original_text,
            });
        }
    }

    cues
}

/// Parse a WebVTT file: `WEBVTT` header, cue blocks separated by blank lines,
/// `mm:ss.mmm` or `hh:mm:ss.mmm` timings with an optional `--> settings`
/// tail, optional cue ids on the line before the timing.
pub fn parse_vtt(content: &str) -> Vec<SubtitleCue> {
    let cleaned = strip_bom(content);
    let normalized = normalize_newlines(cleaned);
    // A non-VTT file parses to zero cues rather than garbage.
    if !normalized.trim_start().starts_with("WEBVTT") {
        return Vec::new();
    }

    let mut cues: Vec<SubtitleCue> = Vec::new();
    for block in normalized.split("\n\n") {
        let lines: Vec<&str> = block.split('\n').collect();
        let Some(time_line_idx) = lines.iter().position(|l| l.contains("-->")) else {
            continue;
        };
        // A cue may carry an id line above the timing; without one it gets a
        // positional id (VTT ids are optional, unlike SRT numbering).
        let id = time_line_idx
            .checked_sub(1)
            .filter(|&i| !lines[i].trim().is_empty())
            .map(|i| lines[i].trim().to_string())
            .unwrap_or_else(|| format!("cue-{}", cues.len() + 1));

        let time_parts: Vec<&str> = lines[time_line_idx].split("-->").collect();
        if time_parts.len() != 2 {
            continue;
        }
        // Drop any cue settings after the end time (`align:start` etc.).
        let end_stamp = time_parts[1].trim().split_whitespace().next().unwrap_or("");
        let Some(start_time) = parse_vtt_time(time_parts[0].trim()) else {
            continue;
        };
        let Some(end_time) = parse_vtt_time(end_stamp) else {
            continue;
        };
        if start_time >= end_time {
            continue;
        }

        let original_text = lines[time_line_idx + 1..].join("\n").trim().to_string();
        let text = strip_html_tags(&original_text).replace('\n', " ");
        if text.is_empty() {
            continue;
        }

        cues.push(SubtitleCue {
            id,
            start_time,
            end_time,
            text,
            original_text,
        });
    }

    cues
}

/// Sniff the format from content: ASS headers, the `WEBVTT` magic, or the SRT
/// timestamp pattern. `None` for unrecognized content.
pub fn detect_subtitle_format(content: &str) -> Option<SubtitleFormat> {
    if content.is_empty() {
        return None;
    }
    let cleaned = strip_bom(content).trim();

    if cleaned.starts_with("[Script Info]")
        || cleaned.contains("[V4+ Styles]")
        || cleaned.contains("[V4 Styles]")
    {
        return Some(SubtitleFormat::Ass);
    }

    if cleaned.starts_with("WEBVTT") {
        return Some(SubtitleFormat::Vtt);
    }

    let looks_srt_time = |line: &str| -> bool {
        let line = line.trim_start();
        let bytes = line.as_bytes();
        // "00:00:01,000 --> 00:00:03,000" — two hh:mm:ss[,.]mmm stamps.
        if bytes.len() < 29 {
            return false;
        }
        parse_srt_time(&line[..12]).is_some()
            && line.as_bytes()[12..15].iter().all(|b| *b == b' ' || *b == b'-')
            && line.as_bytes()[15] == b'>'
            && parse_srt_time(&line[line.len() - 12..]).is_some()
    };
    if cleaned.lines().any(looks_srt_time) {
        return Some(SubtitleFormat::Srt);
    }
    if cleaned.contains("-->")
        && cleaned
            .lines()
            .any(|l| parse_srt_time(l.trim()).is_some())
    {
        return Some(SubtitleFormat::Srt);
    }

    None
}

/// Parse content of a known format; empty content parses to zero cues.
pub fn parse_subtitle(content: &str, format: SubtitleFormat) -> Vec<SubtitleCue> {
    if content.trim().is_empty() {
        return Vec::new();
    }
    match format {
        SubtitleFormat::Srt => parse_srt(content),
        SubtitleFormat::Ass => parse_ass(content),
        SubtitleFormat::Vtt => parse_vtt(content),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // ===================== strip_bom =====================

    #[test]
    fn should_remove_utf8_bom_from_string_start() {
        assert_eq!(strip_bom("\u{feff}hello"), "hello");
    }

    #[test]
    fn should_return_string_unchanged_if_no_bom() {
        assert_eq!(strip_bom("hello"), "hello");
    }

    #[test]
    fn should_handle_empty_string() {
        assert_eq!(strip_bom(""), "");
    }

    #[test]
    fn should_not_remove_bom_like_characters_in_the_middle() {
        assert_eq!(strip_bom("hello\u{feff}world"), "hello\u{feff}world");
    }

    // ===================== strip_html_tags =====================

    #[test]
    fn should_remove_italic_tags() {
        assert_eq!(strip_html_tags("<i>Hello</i>"), "Hello");
    }

    #[test]
    fn should_remove_bold_tags() {
        assert_eq!(strip_html_tags("<b>Bold</b> text"), "Bold text");
    }

    #[test]
    fn should_remove_underline_tags() {
        assert_eq!(strip_html_tags("<u>Underlined</u>"), "Underlined");
    }

    #[test]
    fn should_remove_font_tags_with_attributes() {
        assert_eq!(strip_html_tags(r##"<font color="#ff0000">Red</font>"##), "Red");
    }

    #[test]
    fn should_remove_multiple_nested_tags() {
        assert_eq!(strip_html_tags("<i><b>Bold italic</b></i>"), "Bold italic");
    }

    #[test]
    fn should_handle_text_without_tags() {
        assert_eq!(strip_html_tags("Plain text"), "Plain text");
    }

    #[test]
    fn should_handle_empty_string_for_tag_stripping() {
        assert_eq!(strip_html_tags(""), "");
    }

    #[test]
    fn should_remove_self_closing_tags() {
        assert_eq!(strip_html_tags("Line 1<br/>Line 2"), "Line 1Line 2");
    }

    // ===================== time parsing =====================

    #[test]
    fn should_parse_standard_srt_timestamp() {
        assert!((parse_srt_time("00:02:17,440").unwrap() - 137.44).abs() < 1e-9);
    }

    #[test]
    fn should_parse_zero_srt_timestamp() {
        assert_eq!(parse_srt_time("00:00:00,000").unwrap(), 0.0);
    }

    #[test]
    fn should_parse_srt_hours_correctly() {
        assert!((parse_srt_time("01:30:45,500").unwrap() - 5445.5).abs() < 1e-9);
    }

    #[test]
    fn should_handle_srt_comma_separator() {
        assert!((parse_srt_time("00:01:23,456").unwrap() - 83.456).abs() < 1e-9);
    }

    #[test]
    fn should_handle_srt_period_separator() {
        assert!((parse_srt_time("00:01:23.456").unwrap() - 83.456).abs() < 1e-9);
    }

    #[test]
    fn should_return_none_for_invalid_srt_format() {
        assert_eq!(parse_srt_time("invalid"), None);
        assert_eq!(parse_srt_time(""), None);
        assert_eq!(parse_srt_time("01:23"), None);
    }

    #[test]
    fn should_parse_standard_ass_timestamp() {
        assert!((parse_ass_time("0:02:17.44").unwrap() - 137.44).abs() < 1e-9);
    }

    #[test]
    fn should_parse_zero_ass_timestamp() {
        assert_eq!(parse_ass_time("0:00:00.00").unwrap(), 0.0);
    }

    #[test]
    fn should_parse_ass_hours_correctly() {
        assert!((parse_ass_time("1:30:45.50").unwrap() - 5445.5).abs() < 1e-9);
    }

    #[test]
    fn should_handle_ass_centiseconds() {
        assert!((parse_ass_time("0:01:23.99").unwrap() - 83.99).abs() < 1e-9);
    }

    #[test]
    fn should_return_none_for_invalid_ass_format() {
        assert_eq!(parse_ass_time("invalid"), None);
        assert_eq!(parse_ass_time(""), None);
    }

    // ===================== format_time =====================

    #[test]
    fn should_format_zero_seconds() {
        assert_eq!(format_time(0.0), "00:00:00,000");
    }

    #[test]
    fn should_format_with_milliseconds() {
        assert_eq!(format_time(137.44), "00:02:17,440");
    }

    #[test]
    fn should_format_hours() {
        assert_eq!(format_time(3661.5), "01:01:01,500");
    }

    #[test]
    fn should_format_with_leading_zeros() {
        assert_eq!(format_time(5.007), "00:00:05,007");
    }

    // ===================== parseSRT =====================

    #[test]
    fn should_parse_a_simple_srt_cue() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\nHello World";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 1);
        assert_eq!(
            cues[0],
            SubtitleCue {
                id: "1".to_string(),
                start_time: 1.0,
                end_time: 3.0,
                text: "Hello World".to_string(),
                original_text: "Hello World".to_string(),
            }
        );
    }

    #[test]
    fn should_parse_multiple_srt_cues() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\nFirst\n\n2\n00:00:05,000 --> 00:00:07,500\nSecond";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 2);
        assert_eq!(cues[0].text, "First");
        assert_eq!(cues[1].text, "Second");
    }

    #[test]
    fn should_handle_large_srt_timestamps() {
        let srt = "1\n01:30:45,500 --> 01:35:20,000\nLong video";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 1);
        assert!((cues[0].start_time - 5445.5).abs() < 1e-9);
        assert!((cues[0].end_time - 5720.0).abs() < 1e-9);
    }

    #[test]
    fn should_join_multi_line_text_with_spaces() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\nLine one\nLine two";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Line one Line two");
    }

    #[test]
    fn should_preserve_original_text_with_newlines() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\nLine one\nLine two";
        let cues = parse_srt(srt);
        assert_eq!(cues[0].original_text, "Line one\nLine two");
    }

    #[test]
    fn should_strip_italic_tags() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n<i>Emphasized</i>";
        let cues = parse_srt(srt);
        assert_eq!(cues[0].text, "Emphasized");
        assert_eq!(cues[0].original_text, "<i>Emphasized</i>");
    }

    #[test]
    fn should_strip_bold_tags() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n<b>Bold text</b>";
        let cues = parse_srt(srt);
        assert_eq!(cues[0].text, "Bold text");
    }

    #[test]
    fn should_strip_font_tags_with_attributes() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n<font color=\"#ff0000\">Red text</font>";
        let cues = parse_srt(srt);
        assert_eq!(cues[0].text, "Red text");
    }

    #[test]
    fn should_strip_nested_tags() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n<i><b>Bold and italic</b></i>";
        let cues = parse_srt(srt);
        assert_eq!(cues[0].text, "Bold and italic");
    }

    #[test]
    fn should_strip_underline_tags() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n<u>Underlined</u>";
        let cues = parse_srt(srt);
        assert_eq!(cues[0].text, "Underlined");
    }

    #[test]
    fn should_handle_utf8_bom_at_start_of_file() {
        let srt = "\u{feff}1\n00:00:01,000 --> 00:00:03,000\nHello";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hello");
    }

    #[test]
    fn should_handle_crlf_line_endings() {
        let srt = "1\r\n00:00:01,000 --> 00:00:03,000\r\nHello";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hello");
    }

    #[test]
    fn should_handle_cr_line_endings() {
        let srt = "1\r00:00:01,000 --> 00:00:03,000\rHello";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hello");
    }

    #[test]
    fn should_skip_empty_cues() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n\n\n2\n00:00:05,000 --> 00:00:07,000\nValid";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Valid");
    }

    #[test]
    fn should_skip_cues_with_malformed_timestamps() {
        let srt = "1\ninvalid timestamp\nBad cue\n\n2\n00:00:05,000 --> 00:00:07,000\nGood cue";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Good cue");
    }

    #[test]
    fn should_skip_cues_where_start_is_after_end() {
        let srt = "1\n00:00:05,000 --> 00:00:03,000\nBackwards time";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 0);
    }

    #[test]
    fn should_return_empty_array_for_empty_content() {
        assert_eq!(parse_srt(""), Vec::<SubtitleCue>::new());
    }

    #[test]
    fn should_return_empty_array_for_whitespace_only_content() {
        assert_eq!(parse_srt("   \n\n   "), Vec::<SubtitleCue>::new());
    }

    #[test]
    fn should_skip_cues_with_no_text() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 0);
    }

    #[test]
    fn should_handle_period_separator_in_timestamps() {
        let srt = "1\n00:00:01.000 --> 00:00:03.000\nHello";
        let cues = parse_srt(srt);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].start_time, 1.0);
        assert_eq!(cues[0].end_time, 3.0);
    }

    #[test]
    fn should_handle_unicode_text() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\nこんにちは世界";
        let cues = parse_srt(srt);
        assert_eq!(cues[0].text, "こんにちは世界");
    }

    #[test]
    fn should_handle_emoji_in_text() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\nHello 🎬";
        let cues = parse_srt(srt);
        assert_eq!(cues[0].text, "Hello 🎬");
    }

    // ===================== parseASS =====================

    const ASS_HEADER: &str = "[Script Info]\nTitle: Test\nScriptType: v4.00+\nPlayResX: 1920\nPlayResY: 1080\n\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\nStyle: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,2,10,10,10,1\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text";

    #[test]
    fn should_parse_a_simple_ass_dialogue_line() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hello World");
        let cues = parse_ass(&ass);
        assert_eq!(cues.len(), 1);
        assert_eq!(
            cues[0],
            SubtitleCue {
                id: "0".to_string(),
                start_time: 1.0,
                end_time: 3.0,
                text: "Hello World".to_string(),
                original_text: "Hello World".to_string(),
            }
        );
    }

    #[test]
    fn should_parse_multiple_dialogue_lines() {
        let ass = format!(
            "{ASS_HEADER}\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,First\n\
             Dialogue: 0,0:00:05.00,0:00:07.50,Default,,0,0,0,,Second"
        );
        let cues = parse_ass(&ass);
        assert_eq!(cues.len(), 2);
        assert_eq!(cues[0].text, "First");
        assert_eq!(cues[1].text, "Second");
    }

    #[test]
    fn should_handle_large_ass_timestamps() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,1:30:45.50,1:35:20.00,Default,,0,0,0,,Long video");
        let cues = parse_ass(&ass);
        assert_eq!(cues.len(), 1);
        assert!((cues[0].start_time - 5445.5).abs() < 1e-9);
        assert!((cues[0].end_time - 5720.0).abs() < 1e-9);
    }

    #[test]
    fn should_strip_bold_formatting_code() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{{\\b1}}Bold{{\\b0}}");
        let cues = parse_ass(&ass);
        assert_eq!(cues[0].text, "Bold");
    }

    #[test]
    fn should_strip_italic_formatting_code() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{{\\i1}}Italic{{\\i0}}");
        let cues = parse_ass(&ass);
        assert_eq!(cues[0].text, "Italic");
    }

    #[test]
    fn should_convert_backslash_uppercase_n_to_newline_in_original_text() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Line one\\NLine two");
        let cues = parse_ass(&ass);
        assert_eq!(cues[0].original_text, "Line one\nLine two");
        assert_eq!(cues[0].text, "Line one Line two");
    }

    #[test]
    fn should_convert_backslash_lowercase_n_to_space() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Line one\\nLine two");
        let cues = parse_ass(&ass);
        assert_eq!(cues[0].original_text, "Line one Line two");
    }

    #[test]
    fn should_strip_color_formatting() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{{\\c&HFF0000&}}Red text");
        let cues = parse_ass(&ass);
        assert_eq!(cues[0].text, "Red text");
    }

    #[test]
    fn should_strip_multiple_formatting_codes() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{{\\b1\\i1}}Bold Italic{{\\b0\\i0}}");
        let cues = parse_ass(&ass);
        assert_eq!(cues[0].text, "Bold Italic");
    }

    #[test]
    fn should_handle_backslash_h_as_space() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hello\\hWorld");
        let cues = parse_ass(&ass);
        assert_eq!(cues[0].text, "Hello World");
    }

    #[test]
    fn should_skip_script_info_section() {
        let ass = "[Script Info]\nTitle: My Subtitles\nScriptType: v4.00+\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hello";
        let cues = parse_ass(ass);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hello");
    }

    #[test]
    fn should_skip_v4_styles_section() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Test");
        let cues = parse_ass(&ass);
        assert!(cues.len() >= 1);
    }

    #[test]
    fn should_only_parse_dialogue_lines_in_events_section() {
        let ass = "[Script Info]\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,In Events\nComment: 0,0:00:05.00,0:00:07.00,Default,,0,0,0,,This is a comment";
        let cues = parse_ass(ass);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "In Events");
    }

    #[test]
    fn should_skip_dialogue_lines_with_invalid_timestamps() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,invalid,0:00:03.00,Default,,0,0,0,,Bad timestamp");
        let cues = parse_ass(&ass);
        assert_eq!(cues.len(), 0);
    }

    #[test]
    fn should_skip_dialogue_lines_where_start_is_after_end() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,0:00:05.00,0:00:03.00,Default,,0,0,0,,Backwards");
        let cues = parse_ass(&ass);
        assert_eq!(cues.len(), 0);
    }

    #[test]
    fn should_return_empty_array_for_content_without_events_section() {
        let ass = "[Script Info]\nTitle: No events";
        assert_eq!(parse_ass(ass), Vec::<SubtitleCue>::new());
    }

    #[test]
    fn should_return_empty_array_for_empty_ass_content() {
        assert_eq!(parse_ass(""), Vec::<SubtitleCue>::new());
    }

    #[test]
    fn should_handle_dialogue_with_commas_in_text_field() {
        let ass = format!("{ASS_HEADER}\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hello, world!");
        let cues = parse_ass(&ass);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hello, world!");
    }

    #[test]
    fn should_skip_dialogue_lines_with_missing_fields() {
        let ass = "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00";
        let cues = parse_ass(ass);
        assert_eq!(cues.len(), 0);
    }

    #[test]
    fn should_handle_utf8_bom_for_ass() {
        let ass = "\u{feff}[Script Info]\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hello";
        let cues = parse_ass(ass);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hello");
    }

    #[test]
    fn should_handle_crlf_line_endings_for_ass() {
        let ass = "[Script Info]\r\n[Events]\r\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\r\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hello";
        let cues = parse_ass(ass);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hello");
    }

    // ===================== parseVTT =====================

    #[test]
    fn should_parse_a_simple_vtt_cue() {
        let vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello World";
        let cues = parse_vtt(vtt);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hello World");
        assert!((cues[0].start_time - 1.0).abs() < 1e-9);
        assert!((cues[0].end_time - 3.0).abs() < 1e-9);
    }

    #[test]
    fn should_parse_vtt_minute_only_timestamps() {
        let vtt = "WEBVTT\n\n01:05.000 --> 01:07.500\nShort form";
        let cues = parse_vtt(vtt);
        assert_eq!(cues.len(), 1);
        assert!((cues[0].start_time - 65.0).abs() < 1e-9);
        assert!((cues[0].end_time - 67.5).abs() < 1e-9);
    }

    #[test]
    fn should_keep_cue_ids_and_settings() {
        let vtt = "WEBVTT\n\nintro-cue\n00:00:01.000 --> 00:00:03.000 align:start\nHello";
        let cues = parse_vtt(vtt);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].id, "intro-cue");
        assert_eq!(cues[0].text, "Hello");
    }

    #[test]
    fn should_parse_multiple_vtt_cues_with_multiline_text() {
        let vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nLine one\nLine two\n\n00:00:05.000 --> 00:00:07.000\nSecond";
        let cues = parse_vtt(vtt);
        assert_eq!(cues.len(), 2);
        assert_eq!(cues[0].text, "Line one Line two");
        assert_eq!(cues[0].original_text, "Line one\nLine two");
        assert_eq!(cues[1].text, "Second");
    }

    #[test]
    fn should_return_empty_for_non_vtt_content() {
        assert_eq!(parse_vtt("1\n00:00:01,000 --> 00:00:03,000\nHello"), Vec::<SubtitleCue>::new());
        assert_eq!(parse_vtt(""), Vec::<SubtitleCue>::new());
    }

    #[test]
    fn should_strip_vtt_voice_tags() {
        let vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n<v Roger>Hello there";
        let cues = parse_vtt(vtt);
        assert_eq!(cues[0].text, "Hello there");
    }

    // ===================== detectSubtitleFormat =====================

    #[test]
    fn should_detect_ass_format_from_script_info_header() {
        let content = "[Script Info]\nTitle: Test\n[V4+ Styles]\nFormat: Name\n[Events]\nFormat: Layer, Start, End, Text\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hello";
        assert_eq!(detect_subtitle_format(content), Some(SubtitleFormat::Ass));
    }

    #[test]
    fn should_detect_ass_format_from_v4_styles_section() {
        let content = "[V4+ Styles]\nFormat: Name\n[Events]\nFormat: Layer, Start, End, Text\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hello";
        assert_eq!(detect_subtitle_format(content), Some(SubtitleFormat::Ass));
    }

    #[test]
    fn should_detect_vtt_format_from_magic_header() {
        let content = "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello";
        assert_eq!(detect_subtitle_format(content), Some(SubtitleFormat::Vtt));
    }

    #[test]
    fn should_detect_srt_format_from_timestamp_pattern() {
        let content = "1\n00:00:01,000 --> 00:00:03,000\nHello";
        assert_eq!(detect_subtitle_format(content), Some(SubtitleFormat::Srt));
    }

    #[test]
    fn should_return_none_for_unrecognized_content() {
        assert_eq!(detect_subtitle_format("Just some random text"), None);
    }

    #[test]
    fn should_return_none_for_empty_content() {
        assert_eq!(detect_subtitle_format(""), None);
    }

    #[test]
    fn should_handle_bom_prefixed_content() {
        let content = "\u{feff}[Script Info]\nTitle: Test";
        assert_eq!(detect_subtitle_format(content), Some(SubtitleFormat::Ass));
    }

    // ===================== parseSubtitle =====================

    #[test]
    fn should_delegate_to_srt_parser_for_srt_format() {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\nHello";
        let cues = parse_subtitle(srt, SubtitleFormat::Srt);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hello");
    }

    #[test]
    fn should_delegate_to_ass_parser_for_ass_format() {
        let ass = "[Script Info]\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Hello";
        let cues = parse_subtitle(ass, SubtitleFormat::Ass);
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hello");
    }

    #[test]
    fn should_return_empty_array_for_empty_content_known_format() {
        assert_eq!(parse_subtitle("", SubtitleFormat::Srt), Vec::<SubtitleCue>::new());
        assert_eq!(parse_subtitle("   ", SubtitleFormat::Vtt), Vec::<SubtitleCue>::new());
    }
}
