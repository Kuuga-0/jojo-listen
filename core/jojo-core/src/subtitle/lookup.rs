//! Cue lookup helpers: the playhead-to-cue queries every playback surface
//! runs per frame, ported from the desktop's linear scans.

use super::types::SubtitleCue;

/// The index of the cue covering `time` (`start <= time <= end`), or `None`.
/// Linear scan, first match — identical to the desktop's `findActiveCueIndex`.
pub fn find_cue_at_time(cues: &[SubtitleCue], time: f64) -> Option<usize> {
    cues.iter()
        .position(|cue| time >= cue.start_time && time <= cue.end_time)
}

/// The first cue that starts strictly after `time` (the next line to display
/// when jumping forward), or `None` past the end.
pub fn find_next_cue(cues: &[SubtitleCue], time: f64) -> Option<usize> {
    cues.iter().position(|cue| cue.start_time > time)
}

/// The last cue that ends strictly before `time` (the previous line when
/// jumping back), or `None` before the first cue.
pub fn find_prev_cue(cues: &[SubtitleCue], time: f64) -> Option<usize> {
    cues.iter().rposition(|cue| cue.end_time < time)
}

/// The cue index nearest the playhead — for "seek to this line" controls:
/// the covering cue if any, otherwise whichever cue starts closest to `time`.
pub fn nearest_cue(cues: &[SubtitleCue], time: f64) -> Option<usize> {
    if let Some(idx) = find_cue_at_time(cues, time) {
        return Some(idx);
    }
    cues.iter()
        .enumerate()
        .min_by(|(_, a), (_, b)| {
            let da = (a.start_time - time).abs();
            let db = (b.start_time - time).abs();
            da.partial_cmp(&db).unwrap_or(std::cmp::Ordering::Equal)
        })
        .map(|(idx, _)| idx)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cue(id: &str, start: f64, end: f64) -> SubtitleCue {
        SubtitleCue {
            id: id.to_string(),
            start_time: start,
            end_time: end,
            text: format!("line {id}"),
            original_text: format!("line {id}"),
        }
    }

    fn cues() -> Vec<SubtitleCue> {
        vec![
            cue("1", 0.0, 2.0),
            cue("2", 2.0, 4.0),
            cue("3", 6.0, 8.0),
        ]
    }

    #[test]
    fn finds_cue_containing_time_inclusive_of_bounds() {
        let c = cues();
        assert_eq!(find_cue_at_time(&c, 1.0), Some(0));
        assert_eq!(find_cue_at_time(&c, 0.0), Some(0));
        assert_eq!(find_cue_at_time(&c, 2.0), Some(0)); // shared boundary: first wins
        assert_eq!(find_cue_at_time(&c, 3.0), Some(1));
        assert_eq!(find_cue_at_time(&c, 7.5), Some(2));
        assert_eq!(find_cue_at_time(&c, 5.0), None); // the gap between cues
        assert_eq!(find_cue_at_time(&c, 9.0), None);
    }

    #[test]
    fn finds_next_cue_after_time() {
        let c = cues();
        assert_eq!(find_next_cue(&c, 1.0), Some(1));
        assert_eq!(find_next_cue(&c, 5.0), Some(2));
        assert_eq!(find_next_cue(&c, 8.5), None);
    }

    #[test]
    fn finds_prev_cue_before_time() {
        let c = cues();
        assert_eq!(find_prev_cue(&c, 3.0), Some(0));
        assert_eq!(find_prev_cue(&c, 6.5), Some(1));
        assert_eq!(find_prev_cue(&c, 1.0), None);
    }

    #[test]
    fn nearest_cue_falls_back_to_closest_start() {
        let c = cues();
        // In the 4..6 gap, cue 3 (starts at 6) is nearer than cue 2 (ends at 4).
        assert_eq!(nearest_cue(&c, 5.8), Some(2));
        assert_eq!(nearest_cue(&c, 4.2), Some(2));
        assert_eq!(nearest_cue(&c, 3.9), Some(1));
    }

    #[test]
    fn empty_cue_list_is_none_everywhere() {
        let c: Vec<SubtitleCue> = Vec::new();
        assert_eq!(find_cue_at_time(&c, 1.0), None);
        assert_eq!(find_next_cue(&c, 1.0), None);
        assert_eq!(find_prev_cue(&c, 1.0), None);
        assert_eq!(nearest_cue(&c, 1.0), None);
    }
}
