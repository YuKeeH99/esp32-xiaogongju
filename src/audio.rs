//! Local filtering and level detection. Do not treat startup bias as speech.
use crate::wire::PCM_BYTES;

#[derive(Default)]
pub struct Audio {
    pub pcm: Vec<i16>,
    levels: Vec<f32>,
    prev: f32,
    high: f32,
}

impl Audio {
    pub fn append(&mut self, block: &[u8]) -> f32 {
        let mut sum = 0.0;
        for bytes in block.as_chunks::<2>().0 {
            let x = f32::from(i16::from_le_bytes([bytes[0], bytes[1]]));
            // Extra high-pass at ~120 Hz for desk vibration and low frequency rumble.
            self.high = 0.954 * (self.high + x - self.prev);
            self.prev = x;
            let y = self.high.round() as i16;
            self.pcm.push(y);
            sum += f32::from(y).powi(2);
        }
        let rms = (sum / (PCM_BYTES / 2) as f32).sqrt();
        self.levels.push(rms);
        ((rms.max(1.0).log10() - 1.6) / 2.0).clamp(0., 1.)
    }

    pub fn has_speech(&self) -> bool {
        if self.levels.len() < 17 {
            return false;
        }
        let mut rms = self.levels[6..].to_vec();
        rms.sort_by(f32::total_cmp);
        let floor = rms[rms.len() / 6];
        // Reject a silent pin, steady background noise and isolated clicks.
        rms.iter()
            .filter(|&&v| v > 55.0 && (v > floor * 1.65 || v > 700.))
            .count()
            >= 4
    }

    pub fn last_chunk(&self) -> Vec<u8> {
        self.pcm
            .iter()
            .skip(self.pcm.len().saturating_sub(PCM_BYTES / 2))
            .flat_map(|s| s.saturating_mul(2).to_le_bytes())
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn quiet_and_click_do_not_copy() {
        let mut mic = Audio::default();
        for _ in 0..30 {
            mic.append(&[0; 640]);
        }
        assert!(!mic.has_speech());
        mic.append(&[45; 640]);
        assert!(!mic.has_speech());
    }
    #[test]
    fn changing_levels_detected() {
        let mut a = Audio::default();
        for i in 0..50 {
            let b: Vec<_> = (0..320)
                .flat_map(|k| {
                    if i % 2 == 0 {
                        ((k % 10) * 160_i16).to_le_bytes()
                    } else {
                        [0, 0]
                    }
                })
                .collect();
            a.append(&b);
        }
        assert!(a.has_speech());
        assert_eq!(a.last_chunk().len(), 640);
    }
}
