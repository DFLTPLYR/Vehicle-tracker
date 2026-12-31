//! Per-camera pipeline: ingest task (ffmpeg) -> latest-frame slot ->
//! dedicated inference thread (YOLOX + ByteTrack + counting + overlay/JPEG).

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

use anyhow::Result;
use chrono::{DateTime, Utc};
use ort::environment::Environment;
use tokio::sync::{Notify, broadcast, mpsc};
use tracing::{error, info, warn};

use crate::config::{CameraConfig, DetectionConfig, TrackingConfig, VideoConfig};
use crate::counting::Counter;
use crate::detect::Detector;
use crate::overlay;
use crate::storage::Storage;
use crate::tracking::Tracker;
use crate::types::{
    CountingLine, CrossingEvent, DetectionResult, FocusRegion, Frame, TrackedDetection,
};
use crate::video::{self, LatestFrameSlot};

#[derive(Debug, Clone, Default)]
pub struct Stats {
    pub inference_ms: f32,
    pub fps: f32,
    pub frames_processed: u64,
    pub last_frame_at: Option<DateTime<Utc>>,
    pub dropped_events: u64,
}

struct Runtime {
    stop: Arc<AtomicBool>,
    ingest: tokio::task::AbortHandle,
    inference: std::thread::JoinHandle<()>,
}

/// Hot-reloadable pipeline settings (detection/tracking/video). Changing
/// any of these restarts camera pipelines with the new values.
#[derive(Debug, Clone, PartialEq)]
pub struct RuntimeCfg {
    pub det_cfg: DetectionConfig,
    pub track_cfg: TrackingConfig,
    pub video_cfg: VideoConfig,
}

#[derive(Clone)]
pub struct PipelineGlobals {
    pub det_cfg: DetectionConfig,
    pub track_cfg: TrackingConfig,
    pub video_cfg: VideoConfig,
    pub storage: Arc<Storage>,
    pub storage_tx: mpsc::Sender<CrossingEvent>,
    /// Runtime toggle for drawing counting lines on frames.
    pub show_lines: Arc<AtomicBool>,
}

pub struct CameraShared {
    pub id: String,
    config: std::sync::Mutex<CameraConfig>,
    pub status_text: Arc<std::sync::Mutex<String>>,
    pub lines: std::sync::RwLock<Vec<CountingLine>>,
    pub focus: std::sync::RwLock<Option<FocusRegion>>,
    slot: Arc<LatestFrameSlot>,
    generation: Arc<AtomicU64>,
    seq: Arc<AtomicU64>,
    latest_result: std::sync::Mutex<Option<Arc<DetectionResult>>>,
    latest_jpeg: std::sync::Mutex<Option<(u64, Arc<Vec<u8>>)>>,
    latest_raw: std::sync::Mutex<Option<(u32, u32, Arc<Vec<u8>>)>>,
    pub result_notify: Notify,
    stats: std::sync::Mutex<Stats>,
    runtime: std::sync::Mutex<Option<Runtime>>,
    result_tx: broadcast::Sender<Arc<DetectionResult>>,
}

impl CameraShared {
    pub fn new(
        config: CameraConfig,
        lines: Vec<CountingLine>,
        focus: Option<FocusRegion>,
    ) -> Self {
        let (result_tx, _) = broadcast::channel(32);
        Self {
            id: config.id.clone(),
            config: std::sync::Mutex::new(config),
            status_text: Arc::new(std::sync::Mutex::new("stopped".into())),
            lines: std::sync::RwLock::new(lines),
            focus: std::sync::RwLock::new(focus),
            slot: Arc::new(LatestFrameSlot::new()),
            generation: Arc::new(AtomicU64::new(0)),
            seq: Arc::new(AtomicU64::new(0)),
            latest_result: std::sync::Mutex::new(None),
            latest_jpeg: std::sync::Mutex::new(None),
            latest_raw: std::sync::Mutex::new(None),
            result_notify: Notify::new(),
            stats: std::sync::Mutex::new(Stats::default()),
            runtime: std::sync::Mutex::new(None),
            result_tx,
        }
    }

    pub fn config(&self) -> CameraConfig {
        self.config.lock().unwrap().clone()
    }
    pub fn set_config(&self, cfg: CameraConfig) {
        *self.config.lock().unwrap() = cfg;
    }
    pub fn status(&self) -> String {
        self.status_text.lock().unwrap().clone()
    }
    pub fn is_running(&self) -> bool {
        self.runtime.lock().unwrap().is_some()
    }
    pub fn latest_result(&self) -> Option<Arc<DetectionResult>> {
        self.latest_result.lock().unwrap().clone()
    }
    pub fn latest_jpeg(&self) -> Option<(u64, Arc<Vec<u8>>)> {
        self.latest_jpeg.lock().unwrap().clone()
    }
    /// Latest unannotated BGR frame (for the counting-line editor).
    pub fn latest_raw(&self) -> Option<(u32, u32, Arc<Vec<u8>>)> {
        self.latest_raw.lock().unwrap().clone()
    }
    pub fn stats(&self) -> Stats {
        self.stats.lock().unwrap().clone()
    }
    pub fn subscribe(&self) -> broadcast::Receiver<Arc<DetectionResult>> {
        self.result_tx.subscribe()
    }
    fn publish(&self, result: Arc<DetectionResult>, jpeg: Arc<Vec<u8>>) {
        *self.latest_result.lock().unwrap() = Some(Arc::clone(&result));
        *self.latest_jpeg.lock().unwrap() = Some((result.frame_seq, jpeg));
        self.result_notify.notify_waiters();
        let _ = self.result_tx.send(result);
    }
}

/// The single ONNX Runtime environment for the process (ort allows only one).
pub fn ort_env() -> &'static Environment {
    static ENV: std::sync::OnceLock<Environment> = std::sync::OnceLock::new();
    ENV.get_or_init(|| {
        let builder = match std::env::var("ORT_DYLIB_PATH") {
            Ok(p) if !p.trim().is_empty() => ort::init_from(p.trim())
                .expect("loading ONNX Runtime from ORT_DYLIB_PATH (check the path / nix develop)"),
            _ => ort::init(),
        };
        builder
            .with_name("car-counter")
            .build()
            .expect("initializing ONNX Runtime environment")
    })
}

pub async fn start_camera(shared: &Arc<CameraShared>, globals: &PipelineGlobals) -> Result<String> {
    {
        let rt = shared.runtime.lock().unwrap();
        if rt.is_some() {
            return Ok(shared.status());
        }
    }
    let cfg = shared.config();
    let stop = Arc::new(AtomicBool::new(false));
    *shared.status_text.lock().unwrap() = "starting".into();

    let ingest = tokio::spawn(video::run_ingest(
        cfg.clone(),
        globals.video_cfg.clone(),
        globals.det_cfg.width,
        globals.det_cfg.max_fps,
        shared.slot.clone(),
        shared.generation.clone(),
        shared.seq.clone(),
        stop.clone(),
        shared.status_text.clone(),
    ));

    let inference = {
        let shared = Arc::clone(shared);
        let stop = stop.clone();
        let det_cfg = globals.det_cfg.clone();
        let track_cfg = globals.track_cfg.clone();
        let storage_tx = globals.storage_tx.clone();
        let show_lines = globals.show_lines.clone();
        std::thread::Builder::new()
            .name(format!("inference-{}", shared.id))
            .spawn(move || {
                inference_loop(shared, det_cfg, track_cfg, storage_tx, show_lines, stop)
            })
            .expect("spawning inference thread")
    };

    *shared.runtime.lock().unwrap() = Some(Runtime {
        stop,
        ingest: ingest.abort_handle(),
        inference,
    });
    let _ = globals.storage.set_camera_status(&shared.id, "starting");
    Ok(shared.status())
}

pub async fn stop_camera(shared: &Arc<CameraShared>) {
    let rt = shared.runtime.lock().unwrap().take();
    let Some(rt) = rt else {
        *shared.status_text.lock().unwrap() = "stopped".into();
        return;
    };
    rt.stop.store(true, Ordering::Relaxed);
    shared.slot.poke();
    rt.ingest.abort();
    // Join the inference thread off the async runtime.
    let _ = tokio::task::spawn_blocking(move || {
        let _ = rt.inference.join();
    })
    .await;
    *shared.status_text.lock().unwrap() = "stopped".into();
}

/// Decides when a detection frame should be saved to disk: once per newly
/// appeared track when tracking is on; without tracking (all ids are 0) on
/// the empty -> occupied transition instead.
#[derive(Default)]
struct AppearanceTracker {
    seen: std::collections::HashSet<u64>,
    prev_any: bool,
}

impl AppearanceTracker {
    /// Returns the first newly appeared track id if this frame should be
    /// saved (0 in the no-tracking fallback), else None.
    fn should_save(&mut self, ids: &[u64], tracking_enabled: bool) -> Option<u64> {
        if tracking_enabled {
            let first_new = ids.iter().copied().find(|id| !self.seen.contains(id));
            self.seen.extend(ids.iter().copied());
            first_new
        } else {
            let any = !ids.is_empty();
            let trigger = any && !self.prev_any;
            self.prev_any = any;
            trigger.then_some(0)
        }
    }

    fn reset(&mut self) {
        self.seen.clear();
        self.prev_any = false;
    }
}

fn save_snapshot(
    dir: &str,
    camera_id: &str,
    frame: &Frame,
    jpeg: &[u8],
    track_id: u64,
) -> Result<String, std::io::Error> {
    let subdir = std::path::Path::new(dir).join(camera_id);
    std::fs::create_dir_all(&subdir)?;
    let stamp = frame.captured_at.format("%Y%m%dT%H%M%S%3f");
    let path = subdir.join(format!("{stamp}_seq{}_track{track_id}.jpg", frame.seq));
    std::fs::write(&path, jpeg)?;
    Ok(path.to_string_lossy().into_owned())
}

fn inference_loop(
    shared: Arc<CameraShared>,
    det_cfg: DetectionConfig,
    track_cfg: TrackingConfig,
    storage_tx: mpsc::Sender<CrossingEvent>,
    show_lines: Arc<AtomicBool>,
    stop: Arc<AtomicBool>,
) {
    let mut detector = match Detector::load(ort_env(), &det_cfg) {
        Ok(d) => d,
        Err(e) => {
            error!(camera = %shared.id, error = format!("{e:#}"), "detector failed to load");
            *shared.status_text.lock().unwrap() = format!("error: {e:#}");
            return;
        }
    };
    let mut tracker = Tracker::new(&track_cfg);
    let mut counter = Counter::new(0.02);
    let mut appearance = AppearanceTracker::default();
    let mut session_id = uuid::Uuid::new_v4().to_string();
    let mut last_seq = 0u64;
    let mut last_generation = 0u64;
    let mut last_frame_ms: Option<i64> = None;
    let mut fps_ema = 0f32;
    let mut inf_ema = 0f32;

    while !stop.load(Ordering::Relaxed) {
        let Some(frame) = shared
            .slot
            .wait_next(last_seq, std::time::Duration::from_millis(200))
        else {
            continue;
        };
        if frame.generation != last_generation {
            if last_generation != 0 {
                warn!(camera = %shared.id, generation = frame.generation, "stream reconnected: resetting tracker/counter");
            }
            tracker.reset();
            counter.reset();
            appearance.reset();
            session_id = uuid::Uuid::new_v4().to_string();
            last_generation = frame.generation;
            last_frame_ms = None;
        }
        last_seq = frame.seq;
        let now_ms = frame.captured_at.timestamp_millis();

        let low_threshold = if track_cfg.enabled {
            track_cfg.low_score_threshold
        } else {
            det_cfg.confidence_threshold
        };
        let t0 = std::time::Instant::now();
        let dets = match detector.detect(&frame, low_threshold) {
            Ok(d) => d,
            Err(e) => {
                warn!(camera = %shared.id, error = format!("{e:#}"), "inference failed");
                Vec::new()
            }
        };
        // Ignore vehicles whose bottom-center point is outside the focus area.
        let focus = shared.focus.read().unwrap().clone();
        let dets: Vec<_> = match &focus {
            None => dets,
            Some(f) => {
                let fw = frame.width.max(1) as f32;
                let fh = frame.height.max(1) as f32;
                dets.into_iter()
                    .filter(|d| f.contains(d.bbox.cx() / fw, d.bbox.y2() / fh))
                    .collect()
            }
        };
        let inference_ms = t0.elapsed().as_secs_f32() * 1000.0;
        inf_ema = if inf_ema == 0.0 {
            inference_ms
        } else {
            0.8 * inf_ema + 0.2 * inference_ms
        };

        let tracked: Vec<TrackedDetection> = if track_cfg.enabled {
            let (high, low): (Vec<_>, Vec<_>) = dets
                .into_iter()
                .partition(|d| d.confidence >= det_cfg.confidence_threshold);
            tracker.update(&high, &low, now_ms)
        } else {
            dets.into_iter()
                .filter(|d| d.confidence >= det_cfg.confidence_threshold)
                .map(|d| TrackedDetection {
                    track_id: 0,
                    class: d.class,
                    confidence: d.confidence,
                    bbox: d.bbox,
                })
                .collect()
        };

        // Decide now (tracked moves into the result below): save this frame
        // once per newly appeared vehicle.
        let snapshot_track = if det_cfg.save_snapshots {
            let ids: Vec<u64> = tracked.iter().map(|t| t.track_id).collect();
            appearance.should_save(&ids, track_cfg.enabled)
        } else {
            None
        };

        let lines = shared.lines.read().unwrap().clone();
        if track_cfg.enabled && !lines.is_empty() {
            counter.expire(now_ms, track_cfg.max_lost_ms);
            for raw in counter.update(&tracked, &lines, frame.width, frame.height, now_ms) {
                let class = tracked
                    .iter()
                    .find(|t| t.track_id == raw.tracking_id)
                    .map(|t| t.class)
                    .unwrap_or(crate::types::VehicleClass::Car);
                let ev = CrossingEvent {
                    camera_id: shared.id.clone(),
                    line_id: raw.line_id,
                    line_name: raw.line_name,
                    session_id: session_id.clone(),
                    tracking_id: raw.tracking_id,
                    vehicle_class: class,
                    direction: raw.direction,
                    confidence: raw.confidence,
                    occurred_at: frame.captured_at,
                };
                if let Err(e) = storage_tx.try_send(ev) {
                    let mut st = shared.stats.lock().unwrap();
                    st.dropped_events += 1;
                    warn!(camera = %shared.id, error = %e, dropped = st.dropped_events, "crossing event queue full, event dropped");
                }
            }
        }

        if let Some(prev) = last_frame_ms {
            let dt = (now_ms - prev).max(1) as f32 / 1000.0;
            let inst = 1.0 / dt;
            fps_ema = if fps_ema == 0.0 {
                inst
            } else {
                0.8 * fps_ema + 0.2 * inst
            };
        }
        last_frame_ms = Some(now_ms);

        let header = format!(
            "FPS {} {}MS",
            fps_ema.round() as i32,
            inf_ema.round() as i32
        );
        // Keep a clean copy of the frame for the mobile line editor.
        let raw = Arc::new(frame.data.clone());
        *shared.latest_raw.lock().unwrap() = Some((frame.width, frame.height, raw));
        let mut buffer = frame.data.clone();
        overlay::draw_overlay(
            &mut buffer,
            frame.width,
            frame.height,
            &tracked,
            &lines,
            show_lines.load(Ordering::Relaxed),
            &header,
        );
        let jpeg = overlay::encode_jpeg(&buffer, frame.width, frame.height)
            .map(Arc::new)
            .unwrap_or_else(|e| {
                warn!(camera = %shared.id, error = %e, "JPEG encode failed");
                Arc::new(Vec::new())
            });

        if let Some(track_id) = snapshot_track {
            if jpeg.is_empty() {
                warn!(camera = %shared.id, "not saving snapshot: JPEG encode failed");
            } else {
                match save_snapshot(&det_cfg.snapshot_dir, &shared.id, &frame, &jpeg, track_id) {
                    Ok(path) => {
                        info!(camera = %shared.id, %path, track_id, "saved detection snapshot")
                    }
                    Err(e) => {
                        warn!(camera = %shared.id, error = %e, "failed to save detection snapshot")
                    }
                }
            }
        }

        let result = Arc::new(DetectionResult {
            camera_id: shared.id.clone(),
            frame_timestamp: frame.captured_at,
            frame_seq: frame.seq,
            frame_width: frame.width,
            frame_height: frame.height,
            detections: tracked,
            inference_ms: inf_ema,
            fps: fps_ema,
        });
        {
            let mut st = shared.stats.lock().unwrap();
            st.inference_ms = inf_ema;
            st.fps = fps_ema;
            st.frames_processed += 1;
            st.last_frame_at = Some(frame.captured_at);
        }
        shared.publish(result, jpeg);
    }
    if shared.status() == "running" {
        *shared.status_text.lock().unwrap() = "stopped".into();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn saves_once_per_track() {
        let mut a = AppearanceTracker::default();
        assert_eq!(a.should_save(&[1], true), Some(1));
        assert_eq!(a.should_save(&[1], true), None);
        assert_eq!(a.should_save(&[1, 2], true), Some(2));
        assert_eq!(a.should_save(&[1, 2], true), None);
        a.reset();
        assert_eq!(
            a.should_save(&[1], true),
            Some(1),
            "ids recycle after reconnect"
        );
    }

    #[test]
    fn fallback_without_tracking_saves_on_empty_to_occupied() {
        let mut a = AppearanceTracker::default();
        assert_eq!(a.should_save(&[], false), None);
        assert_eq!(a.should_save(&[0], false), Some(0));
        assert_eq!(a.should_save(&[0], false), None);
        assert_eq!(a.should_save(&[], false), None);
        assert_eq!(a.should_save(&[0], false), Some(0));
    }

    #[test]
    fn snapshot_file_is_written_with_track_name() {
        let dir = std::env::temp_dir().join("car-counter-test-snapshots");
        let _ = std::fs::remove_dir_all(&dir);
        let frame = Frame {
            seq: 42,
            generation: 1,
            width: 2,
            height: 2,
            data: vec![0u8; 12],
            captured_at: chrono::Utc::now(),
        };
        let path =
            save_snapshot(dir.to_str().unwrap(), "camera-01", &frame, b"fake-jpeg", 7).unwrap();
        assert!(path.contains("camera-01"));
        assert!(path.ends_with("_seq42_track7.jpg"), "got {path}");
        assert_eq!(std::fs::read(&path).unwrap(), b"fake-jpeg");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
