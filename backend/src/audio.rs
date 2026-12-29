//! Offline band-limited conversion and stateless 16 kHz HUD metering.
pub fn resample_16k(pcm: &[f32], rate: u32) -> Vec<f32> {
    tinyasr::lid::resample(pcm, rate, 16000)
}

const HZ: [f32; 12] = [
    90., 135., 200., 300., 450., 670., 1000., 1500., 2200., 3200., 4600., 6600.,
];

pub fn analyze(pcm: &[f32]) -> (f32, [f32; 12]) {
    if pcm.is_empty() {
        return (0., [0.; 12]);
    }
    // Constant-Q resonators, with bandwidth proportional to center frequency.
    let mut a = [0.; 12];
    let mut b = [0.; 12];
    let mut gain = [0.; 12];
    for i in 0..12 {
        let w = std::f32::consts::TAU * HZ[i] / 16000.;
        let alpha = w.sin() / 5.;
        a[i] = 2. * w.cos() / (1. + alpha);
        b[i] = (alpha - 1.) / (1. + alpha);
        gain[i] = alpha / (1. + alpha);
    }
    let (mut prev, mut older, mut power) = ([0.; 12], [0.; 12], [0.; 12]);
    let (mut x1, mut x2, mut sum) = (0., 0., 0.);
    for &x in pcm {
        let x = if x.is_finite() { x.clamp(-1., 1.) } else { 0. };
        sum += x * x;
        for i in 0..12 {
            let y = gain[i] * (x - x2) + a[i] * prev[i] + b[i] * older[i];
            older[i] = prev[i];
            prev[i] = y;
            power[i] += y * y;
        }
        x2 = x1;
        x1 = x;
    }
    let scale = |p: f32| ((1. + 99. * (p / pcm.len() as f32).sqrt()).log10() * 0.5).clamp(0., 1.);
    (scale(sum), power.map(scale))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn tone() {
        assert_eq!(analyze(&[0.; 640]), (0., [0.; 12]));
        for (i, f) in HZ.iter().enumerate() {
            let wave: Vec<_> = (0..1600)
                .map(|k| (std::f32::consts::TAU * f * k as f32 / 16000.).sin())
                .collect();
            let (level, p) = analyze(&wave);
            assert!(level > 0.8 && p.iter().all(|v| *v <= p[i]));
        }
        assert_eq!(resample_16k(&[0.; 480], 48000).len(), 160);
    }
}
