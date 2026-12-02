// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/audio.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! Any device rate to the 16 kHz the WAV files and the models use, and 16 kHz up to an audio copy's rate.

use crate::SAMPLE_RATE;

/// Any rate to 16 kHz, with a windowed-sinc filter: 32 taps up to three input samples per output sample (48 kHz), and
/// 32 more for each three beyond, so its stop band holds at 96 and 192 kHz too; a few hundred thousand to two million
/// multiplications a second.
pub struct Resampler {
    /// Input samples per output sample.
    step: f64,
    /// Where the next output sample is, in input samples from `buf[0]`.
    pos: f64,
    buf: Vec<f32>,
    /// Half the filter's taps.
    half: isize,
    /// The filter at 1024 phases between two input samples, `2 * half` taps each, phase after phase.
    coefficients: Vec<f64>,
}

impl Resampler {
    pub fn new(input_rate: u32) -> Resampler {
        Resampler::between(input_rate, SAMPLE_RATE)
    }

    /// From `input_rate` to `output_rate`, as `new` goes to 16 kHz; an audio copy goes up to the rate its encoder takes
    /// (recording R47).
    pub fn between(input_rate: u32, output_rate: u32) -> Resampler {
        use std::f64::consts::PI;
        let step = input_rate as f64 / output_rate as f64;
        let cutoff = (1.0 / step).min(1.0) * 0.92;
        // The transition band narrows with the cutoff, so the filter lengthens with the step.
        let half = 16 * (step / 3.0).ceil().max(1.0) as isize;
        let taps = 2 * half as usize;
        let mut coefficients = Vec::with_capacity(1024 * taps);
        for phase in 0..1024 {
            let frac = phase as f64 / 1024.0;
            let row: Vec<f64> = (0..taps)
                .map(|index| {
                    let x = index as f64 - (half - 1) as f64 - frac;
                    let sinc = if x.abs() < 1e-9 {
                        1.0
                    } else {
                        (PI * x * cutoff).sin() / (PI * x * cutoff)
                    };
                    let n = (x + half as f64) / (2.0 * half as f64);
                    let window = 0.42 - 0.5 * (2.0 * PI * n).cos() + 0.08 * (4.0 * PI * n).cos();
                    sinc * window
                })
                .collect();
            let norm: f64 = row.iter().sum();
            coefficients.extend(row.iter().map(|coefficient| coefficient / norm));
        }
        Resampler {
            step,
            pos: half as f64,
            buf: vec![0.0; half as usize],
            half,
            coefficients,
        }
    }

    pub fn process(&mut self, input: &[f32], out: &mut Vec<f32>) {
        if (self.step - 1.0).abs() < 1e-9 {
            out.extend_from_slice(input);
            return;
        }
        self.buf.extend_from_slice(input);
        let (half, taps) = (self.half, 2 * self.half as usize);
        while self.pos + (half as f64) < self.buf.len() as f64 {
            let centre = self.pos.floor() as isize;
            let frac = self.pos - centre as f64;
            // The coefficients are computed once per device, not with sin and cos per sample on the audio thread.
            let phase = (frac * 1024.0).floor().clamp(0.0, 1023.0) as usize;
            let start = (centre - half + 1) as usize;
            let value: f64 = self.buf[start..start + taps]
                .iter()
                .zip(&self.coefficients[phase * taps..(phase + 1) * taps])
                .map(|(&sample, &coefficient)| sample as f64 * coefficient)
                .sum();
            out.push(value as f32);
            self.pos += self.step;
        }
        // Keep what the next samples still need.
        let keep_from = (self.pos.floor() as isize - half).max(0) as usize;
        if keep_from > 0 {
            self.buf.drain(..keep_from);
            self.pos -= keep_from as f64;
        }
    }
}

#[cfg(test)]
pub(crate) fn tone(freq: f64, rate: u32, seconds: f64) -> Vec<f32> {
    (0..(rate as f64 * seconds) as usize)
        .map(|i| (2.0 * std::f64::consts::PI * freq * i as f64 / rate as f64).sin() as f32 * 0.5)
        .collect()
}

#[cfg(test)]
mod tests {
    use super::{Resampler, tone};

    #[test]
    fn resampling_keeps_the_length_and_the_tone() {
        let input = tone(440.0, 48_000, 1.0);
        let mut r = Resampler::new(48_000);
        let mut out = Vec::new();
        for chunk in input.chunks(480) {
            r.process(chunk, &mut out);
        }
        assert!(
            (out.len() as i64 - 16_000).abs() < 40,
            "{} samples",
            out.len()
        );
        // Zero crossings of a 440 Hz tone over the middle half second.
        let mid = &out[4000..12000];
        let crossings = mid.windows(2).filter(|w| w[0] <= 0.0 && w[1] > 0.0).count();
        assert!((crossings as i64 - 220).abs() <= 2, "{crossings}");
        let peak = mid.iter().fold(0.0f32, |m, &s| m.max(s.abs()));
        assert!((peak - 0.5).abs() < 0.05, "{peak}");
    }

    #[test]
    fn resampling_suppresses_aliases_and_preserves_non_integer_rate_speech() {
        let rms = |v: &[f32]| (v.iter().map(|x| x * x).sum::<f32>() / v.len() as f32).sqrt();
        for rate in [44_100, 48_000, 96_000, 192_000] {
            let mut converter = Resampler::new(rate);
            let mut speech = Vec::new();
            for chunk in tone(1000.0, rate, 1.0).chunks(441) {
                converter.process(chunk, &mut speech);
            }
            assert!((rms(&speech[2000..14000]) - 0.35355).abs() < 0.02);
            let mut converter = Resampler::new(rate);
            let mut high = Vec::new();
            converter.process(&tone(12_000.0, rate, 1.0), &mut high);
            assert!(rms(&high[2000..14000]) < 0.01, "alias from {rate} Hz");
        }
    }
}
