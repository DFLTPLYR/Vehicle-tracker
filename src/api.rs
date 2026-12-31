//! Axum HTTP API: camera CRUD, detections, counts, lines, events,
//! WebSocket live updates, MJPEG preview, health. Path params use Axum 0.8
//! `{id}` syntax. Auth: when `server.api_token` is set, every route except
//! `/` requires `Authorization: Bearer <token>` (or `?token=` for the
//! browser-facing preview/WebSocket, which cannot set headers).

use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;
use std::sync::atomic::Ordering;

use axum::{
    Json, Router,
    body::Body,
    extract::Request,
    extract::{Path, Query, State, WebSocketUpgrade},
    http::{HeaderValue, StatusCode, header},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use chrono::{NaiveDateTime, TimeZone, Utc};
use futures_util::StreamExt;
use serde::Deserialize;
use tokio::sync::RwLock;
use tower_http::cors::{AllowOrigin, CorsLayer};

use crate::camera::{CameraShared, PipelineGlobals, RuntimeCfg, start_camera, stop_camera};
use crate::config::{CameraConfig, validate_source};
use crate::types::{CountingLine, redact_url};

#[derive(Clone)]
pub struct AppState {
    pub cameras: Arc<RwLock<HashMap<String, Arc<CameraShared>>>>,
    /// Fixed storage plumbing (never changes at runtime).
    pub globals: PipelineGlobals,
    /// Hot-reloadable detection/tracking/video settings.
    pub runtime: Arc<RwLock<RuntimeCfg>>,
    /// Hot-reloadable API token.
    pub api_token: Arc<RwLock<String>>,
}

impl AppState {
    /// Snapshot of current pipeline globals for starting a camera.
    pub async fn pipeline_globals(&self) -> PipelineGlobals {
        let r = self.runtime.read().await;
        PipelineGlobals {
            det_cfg: r.det_cfg.clone(),
            track_cfg: r.track_cfg.clone(),
            video_cfg: r.video_cfg.clone(),
            storage: self.globals.storage.clone(),
            storage_tx: self.globals.storage_tx.clone(),
            show_lines: self.globals.show_lines.clone(),
        }
    }
}

type ApiResult<T> = Result<T, (StatusCode, Json<serde_json::Value>)>;

fn err(status: StatusCode, msg: impl Into<String>) -> (StatusCode, Json<serde_json::Value>) {
    (status, Json(serde_json::json!({ "error": msg.into() })))
}
fn not_found(what: &str) -> (StatusCode, Json<serde_json::Value>) {
    err(StatusCode::NOT_FOUND, format!("{what} not found"))
}

pub fn camera_info(cam: &CameraShared) -> serde_json::Value {
    let cfg = cam.config();
    let stats = cam.stats();
    serde_json::json!({
        "id": cam.id,
        "name": cfg.display_name(),
        "source_type": cfg.source_type,
        "url": redact_url(&cfg.url),
        "enabled": cfg.enabled,
        "status": cam.status(),
        "running": cam.is_running(),
        "fps": stats.fps,
        "inference_ms": stats.inference_ms,
        "last_frame_at": stats.last_frame_at,
        "frames_processed": stats.frames_processed,
        "lines": cam.lines.read().unwrap().clone(),
    })
}

async fn get_camera(state: &AppState, id: &str) -> Option<Arc<CameraShared>> {
    state.cameras.read().await.get(id).cloned()
}

async fn auth(State(state): State<AppState>, req: Request, next: Next) -> Response {
    let token = state.api_token.read().await.clone();
    if token.is_empty() {
        return next.run(req).await;
    }
    let authorized = req
        .headers()
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .map(|v| v == format!("Bearer {token}"))
        .unwrap_or(false)
        || req
            .uri()
            .query()
            .and_then(|q| q.split('&').find_map(|kv| kv.strip_prefix("token=")))
            .map(|t| t == token)
            .unwrap_or(false);
    if authorized {
        next.run(req).await
    } else {
        err(StatusCode::UNAUTHORIZED, "missing or invalid API token").into_response()
    }
}

// ---------------------------------------------------------------- handlers

async fn health(State(state): State<AppState>) -> Json<serde_json::Value> {
    let cams = state.cameras.read().await;
    let mut list: Vec<serde_json::Value> = cams
        .values()
        .map(|c| {
            let stats = c.stats();
            let status = c.status();
            serde_json::json!({
                "id": c.id,
                "status": status,
                "running": c.is_running(),
                "fps": stats.fps,
                "inference_ms": stats.inference_ms,
                "last_frame_at": stats.last_frame_at,
                "frames_processed": stats.frames_processed,
                "dropped_events": stats.dropped_events,
                "error": if status.starts_with("error") { serde_json::Value::String(status.clone()) } else { serde_json::Value::Null },
            })
        })
        .collect();
    list.sort_by(|a, b| a["id"].as_str().cmp(&b["id"].as_str()));
    Json(serde_json::json!({ "status": "ok", "cameras": list }))
}

async fn list_cameras(State(state): State<AppState>) -> Json<Vec<serde_json::Value>> {
    let cams = state.cameras.read().await;
    let mut list: Vec<serde_json::Value> = cams.values().map(|c| camera_info(c)).collect();
    list.sort_by(|a, b| a["id"].as_str().cmp(&b["id"].as_str()));
    Json(list)
}

#[derive(Debug, Deserialize)]
pub struct CameraUpsert {
    pub id: String,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub source_type: Option<String>,
    pub url: String,
    #[serde(default)]
    pub enabled: Option<bool>,
    #[serde(default)]
    pub lines: Vec<CountingLine>,
}

fn upsert_to_config(body: CameraUpsert) -> Result<CameraConfig, String> {
    let cfg = CameraConfig {
        id: body.id,
        name: body.name,
        source_type: body.source_type.unwrap_or_else(|| "rtsp".into()),
        url: body.url,
        enabled: body.enabled.unwrap_or(true),
        lines: body.lines,
    };
    cfg.validate().map_err(|e| e.to_string())?;
    Ok(cfg)
}

async fn create_camera(
    State(state): State<AppState>,
    Json(body): Json<CameraUpsert>,
) -> ApiResult<Json<serde_json::Value>> {
    let cfg = upsert_to_config(body).map_err(|e| err(StatusCode::BAD_REQUEST, e))?;
    {
        let cams = state.cameras.read().await;
        if cams.contains_key(&cfg.id) {
            return Err(err(
                StatusCode::CONFLICT,
                format!("camera {} already exists", cfg.id),
            ));
        }
    }
    let _ = state.globals.storage.upsert_camera(
        &cfg.id,
        cfg.display_name(),
        &cfg.url,
        &cfg.source_type,
        "stopped",
    );
    let saved_lines = if cfg.lines.is_empty() {
        Vec::new()
    } else {
        state
            .globals
            .storage
            .save_lines(&cfg.id, &cfg.lines)
            .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?
    };
    let shared = Arc::new(CameraShared::new(cfg.clone(), saved_lines));
    state
        .cameras
        .write()
        .await
        .insert(cfg.id.clone(), Arc::clone(&shared));
    if cfg.enabled {
        let g = state.pipeline_globals().await;
        let _ = start_camera(&shared, &g).await;
    }
    Ok(Json(camera_info(&shared)))
}

async fn get_one_camera(
    State(state): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<Json<serde_json::Value>> {
    match get_camera(&state, &id).await {
        Some(c) => Ok(Json(camera_info(&c))),
        None => Err(not_found("camera")),
    }
}

#[derive(Debug, Deserialize)]
pub struct CameraPatch {
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub source_type: Option<String>,
    #[serde(default)]
    pub url: Option<String>,
    #[serde(default)]
    pub enabled: Option<bool>,
}

async fn patch_camera(
    State(state): State<AppState>,
    Path(id): Path<String>,
    Json(patch): Json<CameraPatch>,
) -> ApiResult<Json<serde_json::Value>> {
    let Some(shared) = get_camera(&state, &id).await else {
        return Err(not_found("camera"));
    };
    let was_running = shared.is_running();
    if was_running {
        stop_camera(&shared).await;
    }
    let mut cfg = shared.config();
    if let Some(name) = patch.name {
        cfg.name = Some(name);
    }
    if let Some(t) = patch.source_type {
        cfg.source_type = t;
    }
    if let Some(u) = patch.url {
        cfg.url = u;
    }
    if let Some(e) = patch.enabled {
        cfg.enabled = e;
    }
    validate_source(&cfg.source_type, &cfg.url)
        .map_err(|e| err(StatusCode::BAD_REQUEST, e.to_string()))?;
    shared.set_config(cfg.clone());
    let _ = state.globals.storage.upsert_camera(
        &cfg.id,
        cfg.display_name(),
        &cfg.url,
        &cfg.source_type,
        "stopped",
    );
    if cfg.enabled && (was_running || patch.enabled == Some(true)) {
        let g = state.pipeline_globals().await;
        let _ = start_camera(&shared, &g).await;
    }
    Ok(Json(camera_info(&shared)))
}

async fn delete_camera(
    State(state): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<Json<serde_json::Value>> {
    let shared = state.cameras.write().await.remove(&id);
    let Some(shared) = shared else {
        return Err(not_found("camera"));
    };
    stop_camera(&shared).await;
    let _ = state.globals.storage.delete_camera(&id);
    Ok(Json(serde_json::json!({ "id": id, "deleted": true })))
}

async fn start_one(
    State(state): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<Json<serde_json::Value>> {
    let Some(shared) = get_camera(&state, &id).await else {
        return Err(not_found("camera"));
    };
    let g = state.pipeline_globals().await;
    match start_camera(&shared, &g).await {
        Ok(_) => Ok(Json(camera_info(&shared))),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string())),
    }
}

async fn stop_one(
    State(state): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<Json<serde_json::Value>> {
    let Some(shared) = get_camera(&state, &id).await else {
        return Err(not_found("camera"));
    };
    stop_camera(&shared).await;
    let _ = state.globals.storage.set_camera_status(&id, "stopped");
    Ok(Json(camera_info(&shared)))
}

async fn latest_detections(
    State(state): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<Json<serde_json::Value>> {
    let Some(shared) = get_camera(&state, &id).await else {
        return Err(not_found("camera"));
    };
    Ok(Json(match shared.latest_result() {
        Some(r) => serde_json::to_value(&*r).unwrap_or(serde_json::Value::Null),
        None => serde_json::json!({
            "camera_id": id,
            "frame_timestamp": null,
            "frame_seq": 0,
            "frame_width": 0,
            "frame_height": 0,
            "detections": [],
            "inference_ms": 0.0,
            "fps": 0.0,
        }),
    }))
}

async fn snapshot(State(state): State<AppState>, Path(id): Path<String>) -> Response {
    let Some(shared) = get_camera(&state, &id).await else {
        return not_found("camera").into_response();
    };
    match shared.latest_jpeg() {
        Some((_, jpeg)) if !jpeg.is_empty() => (
            StatusCode::OK,
            [(header::CONTENT_TYPE, "image/jpeg")],
            Body::from((*jpeg).clone()),
        )
            .into_response(),
        _ => not_found("snapshot (no frame processed yet)").into_response(),
    }
}

#[derive(Debug, Deserialize)]
pub struct CountsQuery {
    #[serde(default)]
    pub period: Option<String>,
    #[serde(default)]
    pub from: Option<String>,
    #[serde(default)]
    pub to: Option<String>,
    #[serde(default)]
    pub direction: Option<String>,
    #[serde(default)]
    pub line_id: Option<i64>,
}

async fn counts(
    State(state): State<AppState>,
    Path(id): Path<String>,
    Query(q): Query<CountsQuery>,
) -> ApiResult<Json<serde_json::Value>> {
    if get_camera(&state, &id).await.is_none() {
        return Err(not_found("camera"));
    }
    let period = q.period.as_deref().unwrap_or("hour");
    if !matches!(period, "hour" | "day" | "month") {
        return Err(err(
            StatusCode::BAD_REQUEST,
            "period must be 'hour', 'day', or 'month'",
        ));
    }
    let rows = state
        .globals
        .storage
        .counts(
            &id,
            period,
            q.direction.as_deref(),
            q.line_id,
            q.from.as_deref(),
            q.to.as_deref(),
        )
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;

    let mut grouped: BTreeMap<(String, String, String, i64), BTreeMap<String, i64>> =
        BTreeMap::new();
    for (bucket, direction, class, count, line_name, line_id) in rows {
        grouped
            .entry((bucket, direction, line_name, line_id))
            .or_default()
            .insert(class, count);
    }
    let list: Vec<serde_json::Value> = grouped
        .into_iter()
        .map(|((bucket, direction, line_name, line_id), counts)| {
            let mut full: BTreeMap<String, i64> = crate::types::VehicleClass::all()
                .iter()
                .map(|c| (c.name().to_string(), 0))
                .collect();
            full.extend(counts);
            serde_json::json!({
                "camera_id": id,
                "period_start": bucket,
                "period": period,
                "direction": direction,
                "line_id": line_id,
                "line_name": line_name,
                "counts": full,
            })
        })
        .collect();
    Ok(Json(
        serde_json::json!({ "camera_id": id, "period": period, "buckets": list }),
    ))
}

#[derive(Debug, Deserialize)]
pub struct SettingsPatch {
    #[serde(default)]
    pub show_lines: Option<bool>,
}

async fn get_settings(State(state): State<AppState>) -> Json<serde_json::Value> {
    Json(serde_json::json!({
        "show_lines": state.globals.show_lines.load(Ordering::Relaxed),
    }))
}

async fn put_settings(
    State(state): State<AppState>,
    Json(body): Json<SettingsPatch>,
) -> Json<serde_json::Value> {
    if let Some(v) = body.show_lines {
        state.globals.show_lines.store(v, Ordering::Relaxed);
    }
    get_settings(State(state)).await
}

async fn get_lines(
    State(state): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<Json<Vec<CountingLine>>> {
    let Some(shared) = get_camera(&state, &id).await else {
        return Err(not_found("camera"));
    };
    Ok(Json(shared.lines.read().unwrap().clone()))
}

async fn put_lines(
    State(state): State<AppState>,
    Path(id): Path<String>,
    Json(mut lines): Json<Vec<CountingLine>>,
) -> ApiResult<Json<Vec<CountingLine>>> {
    let Some(shared) = get_camera(&state, &id).await else {
        return Err(not_found("camera"));
    };
    for line in &lines {
        line.validate()
            .map_err(|e| err(StatusCode::BAD_REQUEST, e))?;
    }
    for line in lines.iter_mut() {
        line.camera_id = id.clone();
        line.id = None;
    }
    let saved = state
        .globals
        .storage
        .save_lines(&id, &lines)
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    *shared.lines.write().unwrap() = saved.clone();
    Ok(Json(saved))
}

#[derive(Debug, Deserialize)]
pub struct EventsQuery {
    #[serde(default)]
    pub camera_id: Option<String>,
    #[serde(default)]
    pub class: Option<String>,
    #[serde(default)]
    pub direction: Option<String>,
    #[serde(default)]
    pub from: Option<String>,
    #[serde(default)]
    pub to: Option<String>,
    #[serde(default)]
    pub limit: Option<i64>,
    #[serde(default)]
    pub offset: Option<i64>,
}

async fn events(
    State(state): State<AppState>,
    Query(q): Query<EventsQuery>,
) -> ApiResult<Json<serde_json::Value>> {
    let class_name = match &q.class {
        Some(c) => Some(
            crate::types::VehicleClass::parse(c)
                .map(|v| v.name().to_string())
                .ok_or_else(|| {
                    err(
                        StatusCode::BAD_REQUEST,
                        format!("unknown vehicle class '{c}'"),
                    )
                })?,
        ),
        None => None,
    };
    let limit = q.limit.unwrap_or(100).clamp(1, 1000);
    let offset = q.offset.unwrap_or(0).max(0);
    let rows = state
        .globals
        .storage
        .events(
            q.camera_id.as_deref(),
            class_name.as_deref(),
            q.direction.as_deref(),
            q.from.as_deref(),
            q.to.as_deref(),
            limit,
            offset,
        )
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    Ok(Json(
        serde_json::json!({ "events": rows, "limit": limit, "offset": offset }),
    ))
}

async fn ws_detections(
    State(state): State<AppState>,
    Path(id): Path<String>,
    ws: WebSocketUpgrade,
) -> Response {
    let Some(shared) = get_camera(&state, &id).await else {
        return not_found("camera").into_response();
    };
    let mut rx = shared.subscribe();
    ws.on_upgrade(move |socket| async move {
        let mut socket = socket;
        loop {
            match rx.recv().await {
                Ok(result) => {
                    let text = match serde_json::to_string(&*result) {
                        Ok(t) => t,
                        Err(_) => continue,
                    };
                    if socket
                        .send(axum::extract::ws::Message::Text(text.into()))
                        .await
                        .is_err()
                    {
                        break;
                    }
                }
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                    if let Some(latest) = shared.latest_result() {
                        if let Ok(text) = serde_json::to_string(&*latest) {
                            if socket
                                .send(axum::extract::ws::Message::Text(text.into()))
                                .await
                                .is_err()
                            {
                                break;
                            }
                        }
                    }
                }
                Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
            }
        }
    })
    .into_response()
}

async fn preview(State(state): State<AppState>, Path(id): Path<String>) -> Response {
    let Some(shared) = get_camera(&state, &id).await else {
        return not_found("camera").into_response();
    };
    let stream = futures_util::stream::unfold((shared, 0u64), |(shared, last_seq)| async move {
        // Wait for the next annotated frame (also wakes periodically so
        // a dropped viewer / shutdown is noticed).
        loop {
            if let Some((seq, jpeg)) = shared.latest_jpeg() {
                if seq != last_seq && !jpeg.is_empty() {
                    let mut part = format!(
                        "--frame\r\nContent-Type: image/jpeg\r\nContent-Length: {}\r\n\r\n",
                        jpeg.len()
                    )
                    .into_bytes();
                    part.extend_from_slice(&jpeg);
                    part.extend_from_slice(b"\r\n");
                    return Some((Ok::<_, std::convert::Infallible>(part), (shared, seq)));
                }
            }
            tokio::time::timeout(
                std::time::Duration::from_millis(250),
                shared.result_notify.notified(),
            )
            .await
            .ok();
        }
    });
    Response::builder()
        .status(StatusCode::OK)
        .header(
            header::CONTENT_TYPE,
            "multipart/x-mixed-replace; boundary=frame",
        )
        .header(header::CACHE_CONTROL, "no-cache")
        .body(Body::from_stream(stream))
        .unwrap_or_else(|_| {
            err(StatusCode::INTERNAL_SERVER_ERROR, "preview build failed").into_response()
        })
}

/// Parse a saved snapshot filename `{stamp}_seq{N}_track{M}.jpg` where
/// stamp is `%Y%m%dT%H%M%S` + 3-digit millis (UTC, see camera::save_snapshot).
pub fn parse_snapshot_filename(name: &str) -> Option<(chrono::DateTime<Utc>, u64, u64)> {
    let stem = name.strip_suffix(".jpg")?;
    let mut parts = stem.split('_');
    let stamp = parts.next()?;
    let seq: u64 = parts.next()?.strip_prefix("seq")?.parse().ok()?;
    let track: u64 = parts.next()?.strip_prefix("track")?.parse().ok()?;
    if parts.next().is_some() || stamp.len() != 18 {
        return None;
    }
    let (base, millis) = stamp.split_at(15);
    let naive = NaiveDateTime::parse_from_str(base, "%Y%m%dT%H%M%S").ok()?;
    let ms: i64 = millis.parse().ok()?;
    Some((
        Utc.from_utc_datetime(&(naive + chrono::Duration::milliseconds(ms))),
        seq,
        track,
    ))
}

pub fn valid_snapshot_filename(name: &str) -> bool {
    !name.is_empty()
        && name.len() > 4
        && name.ends_with(".jpg")
        && !name.contains('/')
        && !name.contains('\\')
        && !name.contains("..")
}

/// Saved snapshot files for a camera, newest first (filename sorts by time).
pub fn list_snapshot_files(camera_dir: &std::path::Path) -> Vec<std::path::PathBuf> {
    let Ok(entries) = std::fs::read_dir(camera_dir) else {
        return Vec::new();
    };
    let mut files: Vec<std::path::PathBuf> = entries
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            p.extension().is_some_and(|x| x == "jpg")
                && p.file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(valid_snapshot_filename)
        })
        .collect();
    files.sort_by(|a, b| b.file_name().cmp(&a.file_name()));
    files
}

async fn camera_snapshot_dir(state: &AppState, camera_id: &str) -> std::path::PathBuf {
    std::path::Path::new(&state.runtime.read().await.det_cfg.snapshot_dir).join(camera_id)
}

#[derive(Debug, Deserialize, Default)]
pub struct SnapshotsQuery {
    #[serde(default)]
    pub limit: Option<i64>,
    #[serde(default)]
    pub offset: Option<i64>,
}

async fn list_snapshots(
    State(state): State<AppState>,
    Path(id): Path<String>,
    Query(q): Query<SnapshotsQuery>,
) -> ApiResult<Json<serde_json::Value>> {
    if get_camera(&state, &id).await.is_none() {
        return Err(not_found("camera"));
    }
    let dir = camera_snapshot_dir(&state, &id).await;
    let files = list_snapshot_files(&dir);
    let total = files.len() as i64;
    let limit = q.limit.unwrap_or(100).clamp(1, 500);
    let offset = q.offset.unwrap_or(0).max(0);
    let page: Vec<serde_json::Value> = files
        .into_iter()
        .skip(offset as usize)
        .take(limit as usize)
        .map(|path| {
            let filename = path
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or_default()
                .to_string();
            let parsed = parse_snapshot_filename(&filename);
            serde_json::json!({
                "filename": filename,
                "url": format!("/api/v1/cameras/{id}/snapshots/{filename}"),
                "captured_at": parsed.as_ref().map(|(t, _, _)| t.to_rfc3339()),
                "frame_seq": parsed.as_ref().map(|(_, s, _)| *s),
                "track_id": parsed.as_ref().map(|(_, _, t)| *t),
                "size_bytes": std::fs::metadata(&path).map(|m| m.len()).unwrap_or(0),
            })
        })
        .collect();
    Ok(Json(serde_json::json!({
        "camera_id": id,
        "total": total,
        "limit": limit,
        "offset": offset,
        "snapshots": page,
    })))
}

async fn download_snapshot(
    State(state): State<AppState>,
    Path((id, file)): Path<(String, String)>,
) -> Response {
    if get_camera(&state, &id).await.is_none() {
        return not_found("camera").into_response();
    }
    if !valid_snapshot_filename(&file) {
        return err(StatusCode::BAD_REQUEST, "invalid snapshot filename").into_response();
    }
    let path = camera_snapshot_dir(&state, &id).await.join(&file);
    match tokio::fs::read(&path).await {
        Ok(bytes) => (
            StatusCode::OK,
            [(header::CONTENT_TYPE, "image/jpeg")],
            Body::from(bytes),
        )
            .into_response(),
        Err(_) => not_found("snapshot").into_response(),
    }
}

async fn openapi() -> ([(axum::http::HeaderName, &'static str); 1], &'static str) {
    (
        [(header::CONTENT_TYPE, "application/json")],
        include_str!("../docs/openapi.json"),
    )
}

fn url_encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char)
            }
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

async fn index(State(state): State<AppState>) -> Response {
    let cams = state.cameras.read().await;
    // Browsers can't send Authorization headers on <img>/link loads, so
    // pass the token as a query param when one is configured (mobile view).
    let token = state.api_token.read().await.clone();
    let auth_suffix = if token.is_empty() {
        String::new()
    } else {
        format!("?token={}", url_encode(&token))
    };
    let mut items = String::new();
    let mut previews = String::new();
    let mut ids: Vec<&String> = cams.keys().collect();
    ids.sort();
    for id in ids {
        let cam = &cams[id];
        items.push_str(&format!(
            "<li>{} ({}) — <a href=\"/api/cameras/{id}{auth_suffix}\">api</a></li>\n",
            cam.id,
            cam.status()
        ));
        previews.push_str(&format!(
            "<h2>{}</h2><img src=\"/preview/{id}{auth_suffix}\" style=\"max-width:100%\"><br>\n",
            cam.id
        ));
    }
    let html = format!(
        "<!DOCTYPE html><html><head><title>car-counter</title></head><body>
<h1>car-counter</h1><ul>{items}</ul>{previews}
<p>API: <a href=\"/api/health{auth_suffix}\">/api/health</a> · WebSocket: /ws/cameras/&#123;id&#125;</p>
</body></html>"
    );
    (
        StatusCode::OK,
        [(header::CONTENT_TYPE, "text/html; charset=utf-8")],
        html,
    )
        .into_response()
}

pub fn router(state: AppState, cors_origins: &[String]) -> Router {
    let cors = if cors_origins.is_empty() {
        CorsLayer::permissive()
    } else {
        let origins: Vec<HeaderValue> = cors_origins
            .iter()
            .filter_map(|o| HeaderValue::from_str(o).ok())
            .collect();
        CorsLayer::new().allow_origin(AllowOrigin::list(origins))
    };

    // API routes are mounted at both /api (legacy) and /api/v1 (canonical
    // for mobile clients); handlers are shared via nest().
    fn api_routes() -> Router<AppState> {
        Router::new()
            .route("/health", get(health))
            .route("/cameras", get(list_cameras).post(create_camera))
            .route(
                "/cameras/{id}",
                get(get_one_camera)
                    .patch(patch_camera)
                    .delete(delete_camera),
            )
            .route("/cameras/{id}/start", post(start_one))
            .route("/cameras/{id}/stop", post(stop_one))
            .route("/cameras/{id}/detections", get(latest_detections))
            .route("/cameras/{id}/snapshot.jpg", get(snapshot))
            .route("/cameras/{id}/snapshots", get(list_snapshots))
            .route("/cameras/{id}/snapshots/{file}", get(download_snapshot))
            .route("/cameras/{id}/counts", get(counts))
            .route("/cameras/{id}/lines", get(get_lines).put(put_lines))
            .route("/settings", get(get_settings).put(put_settings))
            .route("/events", get(events))
            .route("/openapi.json", get(openapi))
            .route("/ws/cameras/{id}", get(ws_detections))
    }

    let protected = Router::new()
        .nest("/api", api_routes())
        .nest("/api/v1", api_routes())
        .route("/ws/cameras/{id}", get(ws_detections))
        .route("/preview/{id}", get(preview))
        .layer(middleware::from_fn_with_state(state.clone(), auth));

    Router::new()
        .route("/", get(index))
        .merge(protected)
        .layer(cors)
        .with_state(state)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_snapshot_filenames() {
        let (t, seq, track) =
            parse_snapshot_filename("20261231T061928739_seq78_track1.jpg").unwrap();
        assert_eq!((seq, track), (78, 1));
        assert_eq!(
            t.format("%Y-%m-%dT%H:%M:%S%.3f").to_string(),
            "2026-12-31T06:19:28.739"
        );
        assert!(parse_snapshot_filename("20261231_seq78_track1.jpg").is_none());
        assert!(parse_snapshot_filename("holiday.jpg").is_none());
        assert!(parse_snapshot_filename("20261231T061928739_seq78.jpg").is_none());
    }

    #[test]
    fn snapshot_filenames_reject_traversal() {
        assert!(valid_snapshot_filename(
            "20261231T061928739_seq78_track1.jpg"
        ));
        assert!(!valid_snapshot_filename("../secret.jpg"));
        assert!(!valid_snapshot_filename("a/b.jpg"));
        assert!(!valid_snapshot_filename("a\\b.jpg"));
        assert!(!valid_snapshot_filename("notes.txt"));
        assert!(!valid_snapshot_filename(".jpg"));
    }

    #[test]
    fn lists_snapshots_newest_first() {
        let dir = std::env::temp_dir().join("car-counter-test-gallery");
        let cam = dir.join("camera-01");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&cam).unwrap();
        for name in [
            "20261231T060000000_seq1_track1.jpg",
            "20261231T061000000_seq2_track1.jpg",
            "20261231T060500000_seq3_track2.jpg",
            "not-a-snapshot.txt",
            "noext",
        ] {
            std::fs::write(cam.join(name), b"x").unwrap();
        }
        let files = list_snapshot_files(&cam);
        let names: Vec<String> = files
            .iter()
            .map(|p| p.file_name().unwrap().to_string_lossy().into_owned())
            .collect();
        assert_eq!(
            names,
            [
                "20261231T061000000_seq2_track1.jpg",
                "20261231T060500000_seq3_track2.jpg",
                "20261231T060000000_seq1_track1.jpg",
            ]
        );
        let _ = std::fs::remove_dir_all(&dir);
    }
}
