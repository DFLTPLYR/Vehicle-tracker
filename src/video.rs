//! Video ingestion: an `ffmpeg` subprocess decodes any source (RTSP via
//! MediaMTX, looping file, V4L2 device) to raw BGR24 frames on stdout.
//! Equivalent pipeline to `rtspsrc ! decodebin ! videoconvert ! appsink`,
//! without dragging GStreamer/OpenCV native bindings into the build.

use std::sync::Arc;

use chrono::Utc;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, BufReader};
use tokio::process::Command;
use tracing::{debug, warn};

use crate::config::{CameraConfig, VideoConfig};
use crate::types::{Frame, redact_url};

/// Latest-frame slot shared between the async ingest task and the blocking
/// inference thread (the newest frame always wins; slow consumers skip).
pub struct LatestFrameSlot {
    state: std::sync::Mutex<Option<Arc<Frame>>>,
    cond: std::sync::Condvar,
}

impl LatestFrameSlot {
    pub fn new() -> Self {
        Self {
            state: std::sync::Mutex::new(None),
            cond: std::sync::Condvar::new(),
        }
    }
    pub fn put(&self, frame: Frame) {
        let mut guard = self.state.lock().unwrap();
        *guard = Some(Arc::new(frame));
        self.cond.notify_all();
    }
    /// Block until a frame with `seq > last_seq` exists; returns None on timeout.
    pub fn wait_next(&self, last_seq: u64, timeout: std::time::Duration) -> Option<Arc<Frame>> {
        let guard = self.state.lock().unwrap();
        let (guard, _timed_out) = self.cond.wait_timeout(guard, timeout).unwrap();
        match &*guard {
            Some(f) if f.seq > last_seq => Some(Arc::clone(f)),
            _ => None,
        }
    }
    pub fn poke(&self) {
        let _guard = self.state.lock().unwrap();
        self.cond.notify_all();
    }
}

/// ffmpeg filter that rotates frames clockwise by `degrees`
/// (transpose=1 is 90° clockwise, transpose=2 is 90° counter-clockwise).
pub fn rotation_filter(degrees: u32) -> Option<&'static str> {
    Some(match degrees % 360 {
        90 => "transpose=1",
        180 => "hflip,vflip",
        270 => "transpose=2",
        _ => return None,
    })
}

pub fn rotated_dims(w: u32, h: u32, degrees: u32) -> (u32, u32) {
    if matches!(degrees % 360, 90 | 270) {
        (h, w)
    } else {
        (w, h)
    }
}

fn even_downscale(src_w: u32, src_h: u32, target_w: u32) -> (u32, u32) {
    let target_w = target_w.max(2);
    let (w, h) = if src_w > target_w {
        let h = ((src_h as u64 * target_w as u64) / src_w as u64) as u32;
        (target_w, h.max(2))
    } else {
        (src_w.max(2), src_h.max(2))
    };
    (w & !1, h & !1)
}

struct ProbeOut {
    width: u32,
    height: u32,
}

async fn probe(cam: &CameraConfig, video_cfg: &VideoConfig, target_w: u32) -> (u32, u32) {
    let mut cmd = Command::new(&video_cfg.ffprobe_path);
    cmd.kill_on_drop(true);
    let mut args: Vec<String> = vec![
        "-v".into(),
        "error".into(),
        "-select_streams".into(),
        "v:0".into(),
        "-show_entries".into(),
        "stream=width,height".into(),
        "-of".into(),
        "csv=p=0".into(),
    ];
    args.extend(input_args(cam, video_cfg, true));
    cmd.args(&args);
    let out = tokio::time::timeout(std::time::Duration::from_secs(10), cmd.output()).await;
    if let Ok(Ok(o)) = out {
        let text = String::from_utf8_lossy(&o.stdout);
        for line in text.lines() {
            let parts: Vec<&str> = line.trim().split(',').collect();
            if parts.len() >= 2 {
                if let (Ok(w), Ok(h)) = (
                    parts[0].trim().parse::<u32>(),
                    parts[1].trim().parse::<u32>(),
                ) {
                    if w > 0 && h > 0 {
                        let p = ProbeOut {
                            width: w,
                            height: h,
                        };
                        let (w, h) = even_downscale(p.width, p.height, target_w);
                        return rotated_dims(w, h, video_cfg.rotate_degrees);
                    }
                }
            }
        }
    }
    debug!(camera = %cam.id, "ffprobe failed, assuming {}x{}", target_w, target_w * 9 / 16);
    rotated_dims(
        target_w & !1,
        (target_w * 9 / 16) & !1,
        video_cfg.rotate_degrees,
    )
}

fn input_args(cam: &CameraConfig, video_cfg: &VideoConfig, for_probe: bool) -> Vec<String> {
    match cam.source_type.to_ascii_lowercase().as_str() {
        "rtsp" | "rtsps" => vec![
            "-rtsp_transport".into(),
            video_cfg.transport.clone(),
            "-i".into(),
            cam.url.clone(),
        ],
        // Probing must not inherit the realtime/loop playback flags.
        "file" if for_probe => vec!["-i".into(), cam.url.clone()],
        "file" => vec![
            "-re".into(),
            "-stream_loop".into(),
            "-1".into(),
            "-i".into(),
            cam.url.clone(),
        ],
        "v4l2" => v4l2_args(&cam.url),
        "usb" => usb_args(&cam.url),
        _ => vec!["-i".into(), cam.url.clone()],
    }
}

fn v4l2_args(url: &str) -> Vec<String> {
    vec![
        "-f".into(),
        "v4l2".into(),
        "-framerate".into(),
        "30".into(),
        "-i".into(),
        url.into(),
    ]
}

#[cfg(not(windows))]
fn usb_args(url: &str) -> Vec<String> {
    v4l2_args(url)
}

#[cfg(windows)]
fn usb_args(url: &str) -> Vec<String> {
    vec!["-f".into(), "dshow".into(), "-i".into(), url.into()]
}

pub fn ffmpeg_args(
    cam: &CameraConfig,
    video_cfg: &VideoConfig,
    w: u32,
    h: u32,
    fps: u32,
) -> Vec<String> {
    let mut args = vec!["-nostdin".into(), "-loglevel".into(), "warning".into()];
    args.extend(input_args(cam, video_cfg, false));
    let vf = match rotation_filter(video_cfg.rotate_degrees) {
        Some(rot) => format!("fps={fps},{rot},scale={w}:{h}"),
        None => format!("fps={fps},scale={w}:{h}"),
    };
    args.extend([
        "-an".into(),
        "-vf".into(),
        vf,
        "-f".into(),
        "rawvideo".into(),
        "-pix_fmt".into(),
        "bgr24".into(),
        "-".into(),
    ]);
    args
}

/// Ingest loop: (re)spawn ffmpeg, stream frames into the latest-frame slot,
/// reconnect with capped exponential backoff, bail out on silent stalls.
pub async fn run_ingest(
    cam: CameraConfig,
    video_cfg: VideoConfig,
    target_width: u32,
    detect_fps: u32,
    slot: Arc<LatestFrameSlot>,
    generation: Arc<std::sync::atomic::AtomicU64>,
    seq: Arc<std::sync::atomic::AtomicU64>,
    stop: Arc<std::sync::atomic::AtomicBool>,
    status: Arc<std::sync::Mutex<String>>,
) {
    use std::sync::atomic::Ordering;
    let stall = std::time::Duration::from_secs(video_cfg.stall_timeout_seconds.max(1));
    let mut backoff = 1u64;

    while !stop.load(Ordering::Relaxed) {
        let (w, h) = probe(&cam, &video_cfg, target_width).await;
        let generation_num = generation.fetch_add(1, Ordering::Relaxed) + 1;
        *status.lock().unwrap() = "starting".into();

        let args = ffmpeg_args(&cam, &video_cfg, w, h, detect_fps.max(1));
        let mut child = match Command::new(&video_cfg.ffmpeg_path)
            .args(&args)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .kill_on_drop(true)
            .spawn()
        {
            Ok(c) => c,
            Err(e) => {
                warn!(camera = %cam.id, error = %e, "failed to spawn ffmpeg (is it installed? nix develop provides it)");
                *status.lock().unwrap() = format!("error: ffmpeg spawn failed: {e}");
                if !video_cfg.reconnect {
                    return;
                }
                tokio::time::sleep(std::time::Duration::from_secs(backoff)).await;
                backoff = (backoff * 2).min(video_cfg.max_backoff_seconds.max(1));
                continue;
            }
        };

        if let Some(stderr) = child.stderr.take() {
            let url = cam.url.clone();
            let cam_id = cam.id.clone();
            tokio::spawn(async move {
                let mut lines = BufReader::new(stderr);
                let mut line = String::new();
                loop {
                    line.clear();
                    match lines.read_line(&mut line).await {
                        Ok(0) | Err(_) => break,
                        Ok(_) => {
                            let redacted = line.replace(&url, &redact_url(&url));
                            debug!(camera = %cam_id, ffmpeg = %redacted.trim());
                        }
                    }
                }
            });
        }

        let mut stdout = match child.stdout.take() {
            Some(s) => s,
            None => break,
        };
        let frame_size = (w * h * 3) as usize;
        let mut buf = vec![0u8; frame_size];
        let mut filled = 0usize;
        let mut last_frame_at = tokio::time::Instant::now();
        let mut frames_this_run = 0u64;
        *status.lock().unwrap() = "running".into();
        debug!(camera = %cam.id, %w, %h, generation = generation_num, "ingest started");

        'read: while !stop.load(Ordering::Relaxed) {
            let remain = frame_size - filled;
            let chunk_result = tokio::time::timeout(
                std::time::Duration::from_millis(500),
                stdout.read(&mut buf[filled..filled + remain]),
            )
            .await;
            match chunk_result {
                Ok(Ok(0)) => break 'read, // EOF
                Ok(Ok(n)) => {
                    filled += n;
                    if filled >= frame_size {
                        let s = seq.fetch_add(1, Ordering::Relaxed) + 1;
                        slot.put(Frame {
                            seq: s,
                            generation: generation_num,
                            width: w,
                            height: h,
                            data: std::mem::replace(&mut buf, vec![0u8; frame_size]),
                            captured_at: Utc::now(),
                        });
                        filled = 0;
                        frames_this_run += 1;
                        last_frame_at = tokio::time::Instant::now();
                    }
                }
                Ok(Err(e)) => {
                    warn!(camera = %cam.id, error = %e, "ffmpeg read failed");
                    break 'read;
                }
                Err(_) => {
                    // Timeout slice: check stop / stall.
                    if last_frame_at.elapsed() > stall {
                        warn!(camera = %cam.id, "video stall: no frames for {:?}, reconnecting", last_frame_at.elapsed());
                        break 'read;
                    }
                }
            }
        }

        let _ = child.kill().await;
        let _ = child.wait().await;
        if stop.load(Ordering::Relaxed) {
            break;
        }
        if frames_this_run >= 10 {
            backoff = 1;
        }
        if !video_cfg.reconnect {
            *status.lock().unwrap() = "stopped".into();
            return;
        }
        *status.lock().unwrap() = "reconnecting".into();
        warn!(camera = %cam.id, "ingest ended after {frames_this_run} frames, reconnecting in {backoff}s");
        tokio::time::sleep(std::time::Duration::from_secs(backoff)).await;
        backoff = (backoff * 2).min(video_cfg.max_backoff_seconds.max(1));
    }
    *status.lock().unwrap() = "stopped".into();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_rtsp_args() {
        let cam = CameraConfig {
            id: "c1".into(),
            name: None,
            source_type: "rtsp".into(),
            url: "rtsp://127.0.0.1:8554/phone/stream".into(),
            enabled: true,
            lines: vec![],
        };
        let args = ffmpeg_args(&cam, &VideoConfig::default(), 1280, 720, 5);
        let joined = args.join(" ");
        assert!(joined.contains("-rtsp_transport tcp"));
        assert!(joined.contains("fps=5,scale=1280:720"));
        assert!(joined.contains("bgr24"));
    }

    #[test]
    fn rotation_swaps_dims_and_inserts_transpose() {
        assert_eq!(rotated_dims(1280, 720, 0), (1280, 720));
        assert_eq!(rotated_dims(1280, 720, 90), (720, 1280));
        assert_eq!(rotated_dims(1280, 720, 270), (720, 1280));
        assert_eq!(rotated_dims(1280, 720, 180), (1280, 720));
        let cam = CameraConfig {
            id: "c1".into(),
            name: None,
            source_type: "rtsp".into(),
            url: "rtsp://127.0.0.1:8554/phone/stream".into(),
            enabled: true,
            lines: vec![],
        };
        let mut vc = VideoConfig::default();
        vc.rotate_degrees = 90;
        let joined = ffmpeg_args(&cam, &vc, 720, 1280, 5).join(" ");
        assert!(
            joined.contains("fps=5,transpose=1,scale=720:1280"),
            "got {joined}"
        );
    }

    #[test]
    fn builds_usb_args() {
        let cam = CameraConfig {
            id: "c1".into(),
            name: None,
            source_type: "usb".into(),
            url: if cfg!(windows) {
                "video=Integrated Camera".into()
            } else {
                "/dev/video0".into()
            },
            enabled: true,
            lines: vec![],
        };
        let joined = ffmpeg_args(&cam, &VideoConfig::default(), 640, 480, 5).join(" ");
        if cfg!(windows) {
            assert!(joined.contains("-f dshow -i video=Integrated Camera"), "got {joined}");
        } else {
            assert!(joined.contains("-f v4l2 -framerate 30 -i /dev/video0"), "got {joined}");
        }
    }

    #[test]
    fn downscale_keeps_even_dims() {
        assert_eq!(even_downscale(1920, 1080, 1280), (1280, 720));
        assert_eq!(even_downscale(640, 480, 1280), (640, 480));
        assert_eq!(even_downscale(641, 481, 1280), (640, 480));
    }
}
