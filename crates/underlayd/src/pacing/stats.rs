//! What happens between a flush reaching the app and the guest hearing of
//! its release, per window of [`WINDOW`], logged as medians, 99th
//! percentiles and maxima.

use std::time::Duration;

use super::MAX_SCANOUTS;

const WINDOW: Duration = Duration::from_secs(5);

#[derive(Default)]
pub struct Window {
    since: Option<std::time::Instant>,
    /// From the flush reaching `present_blob` to its frame being sent to the app.
    pub blit: Vec<Duration>,
    /// From the frame being sent to its flush being let go.
    pub hold: Vec<Duration>,
    /// How far past its due time the timer let a timed flush go.
    pub timer_late: Vec<Duration>,
    /// From a flush being let go to the GPU worker taking the release.
    pub wake: Vec<Duration>,
    pub released: u32,
    /// Flushes that reached `present_blob`, by scanout.
    pub flushes: [u32; MAX_SCANOUTS],
    /// Of those, the ones whose frame went to the app and whose fence was held.
    pub held: [u32; MAX_SCANOUTS],
    /// Releases made while an older flush of another scanout was still held.
    pub overtaking: u32,
}

fn summary(samples: &mut [Duration]) -> String {
    samples.sort_unstable();
    let quantile =
        |fraction: f64| samples.get(((samples.len() as f64 * fraction) as usize).min(samples.len().saturating_sub(1)));
    match (quantile(0.5), quantile(0.99), samples.last()) {
        (Some(p50), Some(p99), Some(max)) => {
            format!(
                "{:.1}/{:.1}/{:.1} ms",
                p50.as_secs_f64() * 1e3,
                p99.as_secs_f64() * 1e3,
                max.as_secs_f64() * 1e3
            )
        }
        _ => "-".into(),
    }
}

impl Window {
    /// Logs and clears the window once [`WINDOW`] has passed since it began.
    pub fn log_when_full(&mut self) {
        let began = *self.since.get_or_insert_with(std::time::Instant::now);
        if began.elapsed() < WINDOW {
            return;
        }
        for (scanout, (flushes, held)) in self.flushes.iter().zip(&self.held).enumerate() {
            if *flushes > 0 {
                log::info!(
                    "scanout {scanout}: {flushes} flushes reached present_blob in {WINDOW:?}, {held} held for the app, {} answered at once",
                    flushes.saturating_sub(*held)
                );
            }
        }
        if self.released > 0 {
            log::info!(
                "pacing, median/p99/max: blit {}, hold {}, timer late {}, worker wake {}; {} of {} releases overtook an older held flush",
                summary(&mut self.blit),
                summary(&mut self.hold),
                summary(&mut self.timer_late),
                summary(&mut self.wake),
                self.overtaking,
                self.released,
            );
        }
        *self = Window::default();
    }
}
