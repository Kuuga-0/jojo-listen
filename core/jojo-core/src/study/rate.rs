//! Playback-rate helpers: the preset ladder every shell's speed control uses.

/// The supported playback-rate presets, ascending. The desktop's list
/// (`0.5 … 2.0`) — the native shells expose the same ladder so muscle memory
/// transfers between devices.
pub const PLAYBACK_RATES: [f64; 7] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

/// The default/neutral rate.
pub const DEFAULT_RATE: f64 = 1.0;

/// Snap an arbitrary rate to the nearest preset, clamped into the ladder
/// (`0.5 ..= 2.0`). Rates outside the ladder never reach the player.
pub fn clamp_rate(rate: f64) -> f64 {
    if rate.is_nan() {
        return DEFAULT_RATE;
    }
    *PLAYBACK_RATES
        .iter()
        .min_by(|a, b| {
            (**a - rate)
                .abs()
                .partial_cmp(&(**b - rate).abs())
                .unwrap_or(std::cmp::Ordering::Equal)
        })
        .unwrap_or(&DEFAULT_RATE)
}

/// The next preset up from `rate` (saturating at 2.0 — "max").
pub fn next_rate(rate: f64) -> f64 {
    let current = clamp_rate(rate);
    match PLAYBACK_RATES.iter().position(|&r| (r - current).abs() < f64::EPSILON) {
        Some(idx) if idx + 1 < PLAYBACK_RATES.len() => PLAYBACK_RATES[idx + 1],
        _ => *PLAYBACK_RATES.last().unwrap(),
    }
}

/// The previous preset down from `rate` (saturating at 0.5 — "min").
pub fn prev_rate(rate: f64) -> f64 {
    let current = clamp_rate(rate);
    match PLAYBACK_RATES.iter().position(|&r| (r - current).abs() < f64::EPSILON) {
        Some(idx) if idx > 0 => PLAYBACK_RATES[idx - 1],
        _ => PLAYBACK_RATES[0],
    }
}

/// Whether `rate` is exactly one of the presets.
pub fn is_supported_rate(rate: f64) -> bool {
    PLAYBACK_RATES.iter().any(|&r| (r - rate).abs() < f64::EPSILON)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exposes_the_full_preset_ladder() {
        assert_eq!(
            PLAYBACK_RATES,
            [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
        );
    }

    #[test]
    fn increases_speed_to_next_preset() {
        assert_eq!(next_rate(1.0), 1.25);
        assert_eq!(next_rate(0.5), 0.75);
        assert_eq!(next_rate(1.75), 2.0);
    }

    #[test]
    fn saturates_at_max() {
        assert_eq!(next_rate(2.0), 2.0);
    }

    #[test]
    fn decreases_speed_to_previous_preset() {
        assert_eq!(prev_rate(1.0), 0.75);
        assert_eq!(prev_rate(1.25), 1.0);
        assert_eq!(prev_rate(2.0), 1.75);
    }

    #[test]
    fn saturates_at_min() {
        assert_eq!(prev_rate(0.5), 0.5);
    }

    #[test]
    fn cycles_through_all_speeds_from_bottom_to_top() {
        let mut rate = PLAYBACK_RATES[0];
        for preset in PLAYBACK_RATES.iter().skip(1) {
            rate = next_rate(rate);
            assert_eq!(rate, *preset);
        }
    }

    #[test]
    fn clamps_arbitrary_rates_to_the_nearest_preset() {
        assert_eq!(clamp_rate(0.6), 0.5); // nearer 0.5 than 0.75
        assert_eq!(clamp_rate(0.7), 0.75); // nearer 0.75
        assert_eq!(clamp_rate(1.1), 1.0); // midway ties toward the lower
        assert_eq!(clamp_rate(1.6), 1.5);
        assert_eq!(clamp_rate(3.0), 2.0); // out of range clamps into the ladder
        assert_eq!(clamp_rate(0.1), 0.5);
        assert_eq!(clamp_rate(f64::NAN), DEFAULT_RATE);
    }

    #[test]
    fn presets_are_supported_and_others_are_not() {
        for rate in PLAYBACK_RATES {
            assert!(is_supported_rate(rate));
        }
        assert!(!is_supported_rate(0.8));
        assert!(!is_supported_rate(2.5));
    }
}
