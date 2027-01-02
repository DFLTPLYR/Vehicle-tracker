mod api;
mod camera;
mod config;
mod counting;
mod detect;
mod overlay;
mod storage;
mod tracking;
mod types;
mod video;

use std::collections::HashMap;
use std::sync::Arc;
use std::sync::atomic::AtomicBool;

use anyhow::{Context, Result};
use tokio::sync::{RwLock, mpsc};
use tracing::{info, warn};

use api::AppState;
use camera::{CameraShared, PipelineGlobals, RuntimeCfg, start_camera, stop_camera};
use config::{AppConfig, CameraConfig};
use storage::Storage;
use types::{CountingLine, CrossingEvent};

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "car_counter=info,info".into()),
        )
        .init();

    let config_path = resolve_config_path(std::env::args().nth(1).as_deref());
    let cfg = if config_path.exists() {
        AppConfig::load(&config_path.to_string_lossy()).context("loading configuration")?
    } else {
        AppConfig::default()
    };
    info!(
        model = %cfg.detection.model,
        cameras = cfg.cameras.len(),
        host = %cfg.server.host,
        port = cfg.server.port,
        "configuration loaded"
    );
    if cfg.server.api_token.is_empty()
        && cfg.server.host != "127.0.0.1"
        && cfg.server.host != "localhost"
    {
        warn!(
            "server.api_token is empty but host is {}; set a token before exposing beyond localhost",
            cfg.server.host
        );
    }

    #[cfg(windows)]
    let _mediamtx = spawn_mediamtx();

    let storage = Arc::new(Storage::open(&cfg.database.path).context("opening database")?);
    let (storage_tx, mut storage_rx) = mpsc::channel::<CrossingEvent>(1024);
    {
        let storage = Arc::clone(&storage);
        tokio::spawn(async move {
            while let Some(ev) = storage_rx.recv().await {
                if let Err(e) = storage.insert_crossing(&ev) {
                    warn!(error = %e, camera = %ev.camera_id, "failed to persist crossing event");
                }
            }
        });
    }

    let globals = PipelineGlobals {
        det_cfg: cfg.detection.clone(),
        track_cfg: cfg.tracking.clone(),
        video_cfg: cfg.video.clone(),
        storage: Arc::clone(&storage),
        storage_tx,
        show_lines: Arc::new(AtomicBool::new(cfg.detection.show_lines)),
    };

    let mut all_cameras = cfg.cameras.clone();
    for api_cam in storage.list_api_cameras().unwrap_or_default() {
        if !all_cameras.iter().any(|c| c.id == api_cam.id) {
            all_cameras.push(api_cam);
        }
    }
    let mut cameras: HashMap<String, Arc<CameraShared>> = HashMap::new();
    for cam_cfg in &all_cameras {
        let _ = storage.upsert_camera(
            &cam_cfg.id,
            cam_cfg.display_name(),
            &cam_cfg.url,
            &cam_cfg.source_type,
            "stopped",
        );
        let lines = seed_lines(&storage, cam_cfg);
        let focus = storage.load_focus(&cam_cfg.id).unwrap_or(None);
        cameras.insert(
            cam_cfg.id.clone(),
            Arc::new(CameraShared::new(cam_cfg.clone(), lines, focus)),
        );
    }

    let state = AppState {
        cameras: Arc::new(RwLock::new(cameras)),
        globals: globals.clone(),
        runtime: Arc::new(RwLock::new(RuntimeCfg {
            det_cfg: cfg.detection.clone(),
            track_cfg: cfg.tracking.clone(),
            video_cfg: cfg.video.clone(),
        })),
        api_token: Arc::new(RwLock::new(cfg.server.api_token.clone())),
        mediamtx_api: Arc::new(RwLock::new(cfg.mediamtx.api_url.clone())),
        mediamtx_rtsp: Arc::new(RwLock::new(cfg.mediamtx.rtsp_url.clone())),
    };

    // Start enabled cameras after the state exists (isolated per camera).
    {
        let snapshot: Vec<Arc<CameraShared>> =
            state.cameras.read().await.values().cloned().collect();
        for cam in snapshot {
            if cam.config().enabled {
                if let Err(e) = start_camera(&cam, &globals).await {
                    warn!(camera = %cam.id, error = %e, "failed to start camera");
                }
            }
        }
    }

    let cameras_handle = state.cameras.clone();
    tokio::spawn(reload_watcher(
        state.clone(),
        config_path.clone(),
        cfg.clone(),
    ));
    let app = api::router(state, &cfg.server.cors_origins);
    let addr = format!("{}:{}", cfg.server.host, cfg.server.port);
    let listener = tokio::net::TcpListener::bind(&addr)
        .await
        .with_context(|| format!("binding {addr}"))?;
    info!("listening on http://{addr} (preview at /, MJPEG at /preview/{{camera_id}})");
    // NOTE: axum's with_graceful_shutdown waits for existing connections to
    // finish — a browser MJPEG preview (or WebSocket) never finishes, so
    // Ctrl-C appeared to hang forever. Instead, race serve() against the
    // shutdown signal and drop everything once it fires.
    tokio::select! {
        res = axum::serve(listener, app) => res.context("serving HTTP")?,
        _ = shutdown_signal() => {
            info!("shutdown signal received, stopping cameras");
            let stop_all = async {
                let cams: Vec<_> = cameras_handle.read().await.values().cloned().collect();
                for cam in cams {
                    stop_camera(&cam).await;
                }
            };
            if tokio::time::timeout(std::time::Duration::from_secs(5), stop_all).await.is_err() {
                warn!("camera stop timed out, exiting anyway");
            }
            info!("shutdown complete");
        }
    }
    Ok(())
}

async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    #[cfg(unix)]
    {
        let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
            .expect("installing SIGTERM handler");
        tokio::select! {
            _ = ctrl_c => {}
            _ = term.recv() => {}
        }
    }
    #[cfg(not(unix))]
    ctrl_c.await;
}

#[cfg(windows)]
struct MediaMtxGuard(std::process::Child);

#[cfg(windows)]
impl Drop for MediaMtxGuard {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[cfg(windows)]
fn spawn_mediamtx() -> Option<MediaMtxGuard> {
    let dir = std::env::current_exe().ok()?.parent()?.to_path_buf();
    let exe = dir.join("mediamtx.exe");
    if !exe.exists() {
        return None;
    }
    match std::process::Command::new(&exe).current_dir(&dir).spawn() {
        Ok(child) => {
            info!(path = %exe.display(), "started bundled MediaMTX");
            Some(MediaMtxGuard(child))
        }
        Err(e) => {
            warn!(path = %exe.display(), error = %e, "failed to start bundled MediaMTX");
            None
        }
    }
}

fn resolve_config_path(arg: Option<&str>) -> std::path::PathBuf {
    if let Some(a) = arg {
        return a.into();
    }
    if let Ok(p) = std::env::var("CAR_COUNTER_CONFIG") {
        return p.into();
    }
    if std::path::Path::new("config/default.toml").exists() {
        return "config/default.toml".into();
    }
    "config/default.toml".into()
}

/// DB lines are authoritative once stored (so PUT changes and line ids
/// survive restarts); config lines only seed a camera with none yet.
fn seed_lines(storage: &Storage, cam_cfg: &CameraConfig) -> Vec<CountingLine> {
    let db_lines = storage.load_lines(&cam_cfg.id).unwrap_or_default();
    if !db_lines.is_empty() {
        return db_lines;
    }
    if cam_cfg.lines.is_empty() {
        return Vec::new();
    }
    match storage.save_lines(&cam_cfg.id, &cam_cfg.lines) {
        Ok(saved) => saved,
        Err(e) => {
            warn!(camera = %cam_cfg.id, error = %e, "failed to save config lines");
            cam_cfg.lines.clone()
        }
    }
}

/// Poll the config file every second and apply valid changes without a
/// restart. Invalid edits are rejected (previous config kept) and logged
/// once per distinct file version. Not reloadable: server host/port and
/// CORS origins (bound/built once at startup).
async fn reload_watcher(state: AppState, path: std::path::PathBuf, initial: AppConfig) {
    let mut current = initial;
    let mut applied_mtime = tokio::fs::metadata(&path)
        .await
        .ok()
        .and_then(|m| m.modified().ok());
    let mut attempted_mtime = applied_mtime;
    loop {
        tokio::time::sleep(std::time::Duration::from_secs(1)).await;
        let Ok(meta) = tokio::fs::metadata(&path).await else {
            continue;
        };
        let Ok(mtime) = meta.modified() else {
            continue;
        };
        if Some(mtime) == applied_mtime || Some(mtime) == attempted_mtime {
            continue;
        }
        attempted_mtime = Some(mtime);
        match AppConfig::load(&path.to_string_lossy()) {
            Ok(new_cfg) => {
                info!(path = %path.display(), "config changed, applying hot reload");
                apply_config(&state, &current, new_cfg.clone()).await;
                current = new_cfg;
                applied_mtime = Some(mtime);
            }
            Err(e) => {
                warn!(path = %path.display(), error = format!("{e:#}"), "config reload rejected, keeping previous config");
            }
        }
    }
}

async fn apply_config(state: &AppState, old: &AppConfig, new: AppConfig) {
    *state.api_token.write().await = new.server.api_token.clone();
    *state.mediamtx_api.write().await = new.mediamtx.api_url.clone();
    *state.mediamtx_rtsp.write().await = new.mediamtx.rtsp_url.clone();

    if old.detection.show_lines != new.detection.show_lines {
        state
            .globals
            .show_lines
            .store(new.detection.show_lines, std::sync::atomic::Ordering::Relaxed);
    }
    let new_runtime = RuntimeCfg {
        det_cfg: new.detection.clone(),
        track_cfg: new.tracking.clone(),
        video_cfg: new.video.clone(),
    };
    let pipeline_changed = *state.runtime.read().await != new_runtime;
    *state.runtime.write().await = new_runtime;
    let globals = state.pipeline_globals().await;
    let storage = &state.globals.storage;

    // Cameras removed from the config: stop and forget (DB rows kept).
    for old_cam in &old.cameras {
        if new.cameras.iter().any(|c| c.id == old_cam.id) {
            continue;
        }
        if let Some(shared) = state.cameras.write().await.remove(&old_cam.id) {
            stop_camera(&shared).await;
            let _ = storage.set_camera_status(&old_cam.id, "stopped");
            info!(camera = %old_cam.id, "hot reload: camera removed, stopped");
        }
    }

    for new_cam in &new.cameras {
        let existing = state.cameras.read().await.get(&new_cam.id).cloned();
        let Some(shared) = existing else {
            // New camera in config: register and start if enabled.
            let _ = storage.upsert_camera(
                &new_cam.id,
                new_cam.display_name(),
                &new_cam.url,
                &new_cam.source_type,
                "stopped",
            );
            let shared = Arc::new(CameraShared::new(
                new_cam.clone(),
                seed_lines(storage, new_cam),
                storage.load_focus(&new_cam.id).unwrap_or(None),
            ));
            state
                .cameras
                .write()
                .await
                .insert(new_cam.id.clone(), Arc::clone(&shared));
            info!(camera = %new_cam.id, "hot reload: camera added");
            if new_cam.enabled {
                let _ = start_camera(&shared, &globals).await;
            }
            continue;
        };

        let cam_changed = old.cameras.iter().find(|c| c.id == new_cam.id) != Some(new_cam);
        if !cam_changed && !pipeline_changed {
            continue;
        }
        let was_running = shared.is_running();
        if was_running {
            stop_camera(&shared).await;
        }
        if cam_changed {
            shared.set_config(new_cam.clone());
            let lines = seed_lines(storage, new_cam);
            *shared.lines.write().unwrap() = lines;
            let _ = storage.upsert_camera(
                &new_cam.id,
                new_cam.display_name(),
                &new_cam.url,
                &new_cam.source_type,
                "stopped",
            );
            info!(camera = %new_cam.id, "hot reload: camera config updated");
        } else {
            info!(camera = %new_cam.id, "hot reload: restarting with new pipeline settings");
        }
        if new_cam.enabled && (was_running || cam_changed) {
            let _ = start_camera(&shared, &globals).await;
        }
    }
    info!("hot reload applied");
}
