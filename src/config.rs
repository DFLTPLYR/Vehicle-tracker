use anyhow::{Context, Result, bail};
use serde::Deserialize;

use crate::types::CountingLine;

#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(default)]
pub struct DetectionConfig {
    pub model: String,
    pub input_size: u32,
    pub confidence_threshold: f32,
    pub nms_iou_threshold: f32,
    pub max_fps: u32,
    /// Frames are downscaled to at most this width before inference.
    pub width: u32,
    pub ort_intra_threads: usize,
    pub ort_inter_threads: usize,
    /// Save the annotated JPEG to `snapshot_dir` the first time each vehicle
    /// (track) appears. Needs tracking enabled for per-vehicle behaviour.
    pub save_snapshots: bool,
    pub snapshot_dir: String,
    /// Draw counting lines on the annotated preview/snapshots.
    pub show_lines: bool,
}

impl Default for DetectionConfig {
    fn default() -> Self {
        Self {
            model: "./models/yolox_tiny.onnx".into(),
            input_size: 416,
            confidence_threshold: 0.40,
            nms_iou_threshold: 0.45,
            max_fps: 5,
            width: 1280,
            ort_intra_threads: 4,
            ort_inter_threads: 1,
            save_snapshots: false,
            snapshot_dir: "data/snapshots".into(),
            show_lines: true,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(default)]
pub struct TrackingConfig {
    pub enabled: bool,
    pub low_score_threshold: f32,
    pub max_lost_ms: i64,
    pub iou_threshold: f32,
}

impl Default for TrackingConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            low_score_threshold: 0.10,
            max_lost_ms: 2000,
            iou_threshold: 0.25,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(default)]
pub struct VideoConfig {
    /// Clockwise rotation (0/90/180/270) applied to incoming frames, for
    /// phone streams (e.g. Larix portrait) that arrive sideways.
    pub rotate_degrees: u32,
    pub ffmpeg_path: String,
    pub ffprobe_path: String,
    pub reconnect: bool,
    pub transport: String,
    pub stall_timeout_seconds: u64,
    pub max_backoff_seconds: u64,
}

impl Default for VideoConfig {
    fn default() -> Self {
        Self {
            rotate_degrees: 0,
            ffmpeg_path: "ffmpeg".into(),
            ffprobe_path: "ffprobe".into(),
            reconnect: true,
            transport: "tcp".into(),
            stall_timeout_seconds: 5,
            max_backoff_seconds: 10,
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(default)]
pub struct ServerConfig {
    pub host: String,
    pub port: u16,
    pub api_token: String,
    pub cors_origins: Vec<String>,
}

impl Default for ServerConfig {
    fn default() -> Self {
        Self {
            host: "127.0.0.1".into(),
            port: 8080,
            api_token: String::new(),
            cors_origins: vec![
                "http://localhost:3000".into(),
                "http://127.0.0.1:3000".into(),
            ],
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(default)]
pub struct DatabaseConfig {
    pub path: String,
}

impl Default for DatabaseConfig {
    fn default() -> Self {
        Self {
            path: "data/car-counter.db".into(),
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(default)]
pub struct MediaMtxConfig {
    /// MediaMTX control API (v3 paths list) used to discover published streams.
    pub api_url: String,
    /// Base RTSP URL returned to mobile clients for each published path.
    pub rtsp_url: String,
}

impl Default for MediaMtxConfig {
    fn default() -> Self {
        Self {
            api_url: "http://127.0.0.1:9997".into(),
            rtsp_url: "rtsp://127.0.0.1:8554".into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct CameraConfig {
    pub id: String,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default = "default_source_type")]
    pub source_type: String,
    pub url: String,
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(default)]
    pub lines: Vec<CountingLine>,
}

fn default_source_type() -> String {
    "rtsp".into()
}
fn default_true() -> bool {
    true
}

impl CameraConfig {
    pub fn display_name(&self) -> &str {
        self.name
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(&self.id)
    }
    pub fn validate(&self) -> Result<()> {
        if self.id.is_empty()
            || !self
                .id
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
        {
            bail!("camera id must be non-empty and contain only [A-Za-z0-9_-]");
        }
        validate_source(&self.source_type, &self.url)?;
        for line in &self.lines {
            line.validate()
                .map_err(|e| anyhow::anyhow!("camera {}: {e}", self.id))?;
        }
        Ok(())
    }
}

/// Accept only expected source schemes. File paths are allowed for `file`
/// sources (test clips); `v4l2` expects a `/dev/videoN` device, while `usb`
/// uses V4L2 on Unix and DirectShow (`video=...`/`audio=...`) on Windows.
pub fn validate_source(source_type: &str, url: &str) -> Result<()> {
    match source_type.to_ascii_lowercase().as_str() {
        "rtsp" | "rtsps" => {
            if !(url.starts_with("rtsp://") || url.starts_with("rtsps://")) {
                bail!("rtsp source url must start with rtsp:// or rtsps://");
            }
        }
        "file" => {
            if url.starts_with("http://") || url.starts_with("https://") {
                bail!("file source url must be a local path");
            }
        }
        "v4l2" => validate_v4l2(url)?,
        "usb" => validate_usb(url)?,
        other => bail!("unknown source_type '{other}' (expected rtsp, rtsps, file, v4l2 or usb)"),
    }
    Ok(())
}

fn validate_v4l2(url: &str) -> Result<()> {
    if !url.starts_with("/dev/video") {
        bail!("v4l2 source url must be a /dev/videoN device");
    }
    Ok(())
}

#[cfg(not(windows))]
fn validate_usb(url: &str) -> Result<()> {
    validate_v4l2(url)
}

#[cfg(windows)]
fn validate_usb(url: &str) -> Result<()> {
    if !(url.starts_with("video=") || url.starts_with("audio=")) {
        bail!("usb source on Windows must be a DirectShow device (video=<name> or audio=<name>)");
    }
    Ok(())
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct AppConfig {
    pub detection: DetectionConfig,
    pub tracking: TrackingConfig,
    pub video: VideoConfig,
    pub server: ServerConfig,
    pub database: DatabaseConfig,
    pub mediamtx: MediaMtxConfig,
    pub cameras: Vec<CameraConfig>,
}

impl AppConfig {
    pub fn validate(&self) -> Result<()> {
        if self.detection.input_size == 0 || self.detection.input_size % 32 != 0 {
            bail!("detection.input_size must be a multiple of 32");
        }
        if !matches!(self.video.rotate_degrees, 0 | 90 | 180 | 270) {
            bail!("video.rotate_degrees must be 0, 90, 180 or 270");
        }
        if !(0.0..=1.0).contains(&self.detection.confidence_threshold) {
            bail!("detection.confidence_threshold must be within 0.0..=1.0");
        }
        for cam in &self.cameras {
            cam.validate()
                .with_context(|| format!("invalid camera {}", cam.id))?;
        }
        Ok(())
    }

    pub fn load(path: &str) -> Result<Self> {
        let text =
            std::fs::read_to_string(path).with_context(|| format!("reading config {path}"))?;
        let cfg: AppConfig =
            toml::from_str(&text).with_context(|| format!("parsing config {path}"))?;
        cfg.validate()?;
        Ok(cfg)
    }

    /// Load `path` if given, else `config/default.toml` if it exists, else defaults.
    pub fn load_or_default(explicit: Option<&str>) -> Result<Self> {
        if let Some(path) = explicit {
            return Self::load(path);
        }
        if let Ok(path) = std::env::var("CAR_COUNTER_CONFIG") {
            return Self::load(&path);
        }
        if std::path::Path::new("config/default.toml").exists() {
            return Self::load("config/default.toml");
        }
        Ok(Self::default())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_plan_config() {
        let cfg: AppConfig = toml::from_str(
            r#"
            [detection]
            model = "./models/yolox_tiny.onnx"
            input_size = 416
            confidence_threshold = 0.40
            max_fps = 5
            [[cameras]]
            id = "camera-01"
            source_type = "rtsp"
            url = "rtsp://127.0.0.1:8554/phone/stream"
            [[cameras.lines]]
            name = "main"
            x1 = 0.0
            y1 = 0.5
            x2 = 1.0
            y2 = 0.5
            "#,
        )
        .unwrap();
        cfg.validate().unwrap();
        assert_eq!(cfg.cameras[0].lines.len(), 1);
        assert!(cfg.cameras[0].enabled);
    }

    #[test]
    fn rejects_bad_sources() {
        assert!(validate_source("rtsp", "http://evil/x").is_err());
        assert!(validate_source("rtsp", "rtsp://127.0.0.1/stream").is_ok());
        assert!(validate_source("file", "/tmp/clip.mp4").is_ok());
        assert!(validate_source("file", "https://evil/clip.mp4").is_err());
        assert!(validate_source("v4l2", "/dev/video0").is_ok());
        assert!(validate_source("v4l2", "/etc/passwd").is_err());
        #[cfg(not(windows))]
        {
            assert!(validate_source("usb", "/dev/video0").is_ok());
            assert!(validate_source("usb", "/etc/passwd").is_err());
        }
    }

    #[cfg(windows)]
    #[test]
    fn validates_dshow_usb_sources() {
        assert!(validate_source("usb", "video=Integrated Camera").is_ok());
        assert!(validate_source("usb", "audio=Microphone").is_ok());
        assert!(validate_source("usb", "Integrated Camera").is_err());
    }
}
