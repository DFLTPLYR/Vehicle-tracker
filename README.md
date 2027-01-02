# car-counter

Vehicle detection and counting backend: RTSP/file/USB (V4L2, or DirectShow on Windows) video → YOLOX-Tiny
(ONNX Runtime) → ByteTrack-style tracking → virtual-line counting → SQLite
storage, exposed over a REST/WebSocket API with an MJPEG browser preview.

Implements `PLAN.md` phases 1–8 in a single Rust crate (modules mirror the
planned crates). YOLOX is Apache-2.0, so closed-source commercial use is fine.
The Flutter mobile client lives in `mobile/` (see `MOBILE_PLAN.md`).

## Quick start (NixOS)

```bash
# model (official pre-exported ONNX, ~19 MB)
curl -fL --create-dirs -o models/yolox_tiny.onnx \
  https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_tiny.onnx
sha256sum models/yolox_tiny.onnx
# 427cc366d34e27ff7a03e2899b5e3671425c262ea2291f88bb942bc1cc70b0f7

cd /storageBtw/Projects/Vehicle-tracker   # must run inside the project dir
nix run . -- config/default.toml     # or: nix build && ./result/bin/car-counter config/default.toml
```

Or use the `justfile` (the Nix dev shell includes the backend toolchain,
Flutter, Java 17 and the Android SDK; recipes re-enter `nix develop`
automatically):

```bash
just build-backend   # target/release/car-counter
just build-mobile    # mobile APK -> ./vehicle-tracker-android.apk
just run             # backend with config/default.toml
just run-mobile      # Flutter app on a connected phone/emulator
just test            # cargo test + flutter test
```

Then open <http://127.0.0.1:8080/> or use the API below. By default no
cameras are configured: add one from the mobile app (Cameras -> Add camera)
or `POST /api/cameras`; those cameras are stored in SQLite and restored on
restart. You can also define `[[cameras]]` in `config/default.toml` (for
example an RTSP stream like `rtsp://127.0.0.1:8554/phone/stream`, a looped
`file`, or a `/dev/videoN` device).

Plain cargo also works (`cargo run --release -- config/default.toml`) if
`ffmpeg`/`ffprobe` are on PATH and `ORT_DYLIB_PATH` points at a compatible
`libonnxruntime.so`. Note: inside `nix develop`, `cargo run` can fail to
dlopen nixpkgs' newest ONNX Runtime (glibc pairing quirk in this nixpkgs);
`nix build`/`nix run` is the supported path and sets `ORT_DYLIB_PATH` and
ffmpeg for you.

The `.github/workflows/windows.yml` workflow builds and tests on
`windows-latest` and uploads a ready-to-run `car-counter-windows-x64`
artifact containing `car-counter.exe`, `ffmpeg.exe`, `ffprobe.exe`,
`onnxruntime.dll`, the model, `config/default.toml`, and `run.bat`. For the
full Windows server + MediaMTX + phone setup, see
[Windows server to mobile (LAN)](#windows-server-to-mobile-lan); for
building from source on Windows see
[Building the server on Windows from source](#building-the-server-on-windows-from-source).
You can also trigger the workflow manually from the Actions tab
(`workflow_dispatch`).

Pushing a version tag (for example `git tag v1.0.0 && git push origin v1.0.0`)
runs both build workflows and attaches `car-counter-windows-x64.zip` and
`vehicle-tracker-android.apk` to a GitHub Release (creating it if needed).

## Windows server to mobile (LAN)

The server binary itself only needs `car-counter.exe`, `ffmpeg.exe`,
`ffprobe.exe`, `onnxruntime.dll`, the model, `config/default.toml` and
`data/` (created automatically). The `car-counter-windows-x64` artifact from
the Actions tab or a release zip already contains all of them.

1. **Get the server files** — download `car-counter-windows-x64.zip`
   (Actions -> Windows build, or a GitHub Release), extract it to a folder
   such as `C:\car-counter`, and edit `config\default.toml` to set a token:

   ```toml
   [server]
   host = "0.0.0.0"
   port = 8080
   api_token = "choose-a-secret"
   ```

   Leave `[mediamtx]` at the defaults when MediaMTX runs on the same PC:
   `api_url = "http://127.0.0.1:9997"`, `rtsp_url = "rtsp://127.0.0.1:8554"`.

2. **Install MediaMTX** (only needed for RTSP streams, including the phone
   camera) — download
   `mediamtx_windows_amd64.zip` from
   <https://github.com/bluenviron/mediamtx/releases>, extract it, and run
   `mediamtx.exe`. Its defaults listen on RTSP port `8554` and control API
   port `9997`. Keep this window open.

3. **Publish the phone stream with Larix or another RTSP app** — set the
   target to `rtsp://<PC-IP>:8554/phone/stream` (for example
   `rtsp://192.168.1.50:8554/phone/stream`). The path name `phone/stream`
   will appear as an available stream in the mobile app. Mount the phone
   upright/landscape as needed — check the backend preview and set
   `[video] rotate_degrees` in `config\default.toml` if it is sideways.

4. **Start the server** — double-click `run.bat` (or run
   `car-counter.exe config\default.toml` after setting
   `ORT_DYLIB_PATH=onnxruntime.dll`). On first launch allow
   `car-counter.exe` through Windows Firewall on **Private networks**, and
   allow inbound TCP on port `8554` if needed for the phone stream, or run
   this in an elevated PowerShell:

   ```powershell
   New-NetFirewallRule -DisplayName "car-counter 8080" -Direction Inbound -Protocol TCP -LocalPort 8080 -Action Allow -Profile Private
   New-NetFirewallRule -DisplayName "MediaMTX RTSP 8554" -Direction Inbound -Protocol TCP -LocalPort 8554 -Action Allow -Profile Private
   ```

   If you only view the phone's stream on the same PC, keep `run.bat` and
   `mediamtx.exe` running; there are no cameras configured by default.

5. **Find the Windows LAN IPv4 address** with `ipconfig` (use the adapter on
   the same Wi-Fi/LAN as the phone, e.g. `192.168.1.50`) and confirm the
   listener is up:

   ```powershell
   netstat -ano | findstr :8080
   ```

6. **Add the camera from the phone** — install `vehicle-tracker-android-apk`
   on the phone, connect it to the same Wi-Fi/LAN, open Settings (gear
   icon), and enter:
   - Server URL: `http://192.168.1.50:8080` (your PC's IP, no trailing slash)
   - API token: the `api_token` from step 1

   Then open **Cameras -> Add camera**. Leave the type as **RTSP stream**,
   tap the available `phone/stream` from the **Available streams** list (or
   enter `rtsp://127.0.0.1:8554/phone/stream` manually), give it a name, and
   tap **Save camera**. The camera is saved on the server and restored after
   a restart.

   Open the camera, wait for the preview, then use **Edit lines** to place
   the counting line (drag the ends/middle, set IN/OUT direction) and
   optionally a focus box. Cars are only counted after a line is saved.

   If the phone cannot connect, first open `http://<PC-IP>:8080/` in the
   phone browser. Check that the Windows network profile is Private, the
   firewall rules are active, and router AP/client isolation is off.

Do not expose port 8080 directly to the internet; use a VPN/Tailscale or a
tunnel if the phone is not on the same LAN.

### Building the server on Windows from source

Install the Rust MSVC toolchain, `ffmpeg`/`ffprobe`, and the ONNX Runtime
release DLL (`onnxruntime.dll`). Set `ORT_DYLIB_PATH` to `onnxruntime.dll`,
download `models/yolox_tiny.onnx`, then:

```powershell
cargo test --locked
cargo build --release --locked
set ORT_DYLIB_PATH=onnxruntime.dll
target\release\car-counter.exe config\default.toml
```

`run.bat` is kept at the repo root and copied into the Windows release
package by `.github/workflows/windows.yml`. Place the exe next to
`config\`, `models\`, `ffmpeg.exe`/`ffprobe.exe`, and `onnxruntime.dll`,
then double-click `run.bat`; it points ONNX Runtime at the bundled DLL and
puts its own folder on `PATH` so the bundled ffmpeg/ffprobe are found.

RTSP and `file` sources work normally; `usb` uses DirectShow, with
`url = "video=<device name>"` (for example `video=Integrated Camera`). Run
`ffmpeg -f dshow -list_devices true -i dummy` to list device names.

## Configuration

`config/default.toml` (see file for all keys). Essentials:

- **Camera types (`source_type`)** — each camera in `[[cameras]]` (or
  `POST /api/v1/cameras`, or the mobile **Add camera** form) has an `id`
  (`[A-Za-z0-9_-]` only), optional `name`, `source_type`, `url`, optional
  `enabled` (default `true`) and optional `lines`. Supported source types:

  | `source_type` | `url` format / example | Notes |
  | --- | --- | --- |
  | `rtsp` | `rtsp://192.168.1.50:8554/phone/stream` | Standard RTSP stream (MediaMTX/Larix/phone/IP camera). `rtsps://` URLs are accepted too; `[video] transport` selects `tcp` (default) or `udp`. |
  | `rtsps` | `rtsps://camera.example/live` | Secure RTSP stream; same validation as `rtsp`, use `rtsps://` for TLS. |
  | `file` | `./data/clip.mp4` or `C:\videos\gate.mp4` | Local video file on the server, looped continuously for testing/replay. Must not be an `http(s)://` URL. |
  | `v4l2` | `/dev/video0` | Linux V4L2 capture device (`/dev/videoN`). |
  | `usb` | Linux: `/dev/video0`; Windows: `video=Integrated Camera` | USB camera. Linux uses V4L2 (`/dev/videoN`); Windows uses FFmpeg DirectShow (`video=<device name>`; run `ffmpeg -f dshow -list_devices true -i dummy` to list names). |

  Example `POST /api/v1/cameras` body (mobile **Add camera** sends the same
  fields):

  ```json
  {
    "id": "gate-cam",
    "name": "Gate camera",
    "source_type": "rtsp",
    "url": "rtsp://127.0.0.1:8554/phone/stream",
    "enabled": true,
    "lines": []
  }
  ```

  `id` is fixed once created; `PATCH /api/v1/cameras/{id}` updates
  `name`/`source_type`/`url`/`enabled`. A new camera has no counting lines
  until you add them with the line editor or `PUT /api/v1/cameras/{id}/lines`.
  Cameras added through the API/mobile app are stored in SQLite and restored
  on restart.
- `[mediamtx]` — control API URL (`api_url`, default `http://127.0.0.1:9997`)
  and RTSP base (`rtsp_url`, default `rtsp://127.0.0.1:8554`) used to list
  published streams in the mobile Add Camera screen.
- `[detection]` — YOLOX-Tiny contract is fixed: 416×416 BGR raw 0–255 input,
  gray-114 padding top-left, `[1,3549,85]` output decoded with strides
  8/16/32. `confidence_threshold` doubles as ByteTrack's high threshold.
- `[video] rotate_degrees` — clockwise correction (0/90/180/270) for
  sideways phone streams (e.g. Larix portrait). Depends on how the phone
  is mounted/held when streaming starts: check the preview puts the sky
  on top, then pick 0/90/270 to match. Sideways vehicles are not
  detected reliably, so upright matters.
- `[tracking]` — enable for counting. Low detections (≥0.10) feed
  ByteTrack's second matching stage; tracks expire after `max_lost_ms`.
- `[detection] show_lines` — draw the magenta counting lines on preview and
  snapshots. Also toggleable live via `PUT /api/settings` (e.g. from the
  mobile app); the runtime toggle resets to the config value on restart.
- `[detection] save_snapshots` — when true, the annotated JPEG is written to
  `snapshot_dir/{camera_id}/{timestamp}_seq{N}_track{ID}.jpg` the first
  frame each vehicle (track) appears. No built-in retention limit: prune
  the directory yourself or the disk eventually fills.
- Lines are relative (0.0–1.0). The database wins once lines are stored:
  edit them with `PUT /api/cameras/{id}/lines`, not by editing TOML after
  the first run. Direction `forward` means crossing from the right side of
  the directed line to its left side (cross-product sign flip), `reverse`
  the opposite. Each track counts at most once per line, after travelling
  a 2%-of-frame-height dead zone past the line.
- `[server] api_token` — when set, all routes except `/` require
  `Authorization: Bearer <token>` (or `?token=` on `/preview` and `/ws`,
  which browsers can't set headers on). Empty = open (localhost dev only).
- Camera passwords in URLs are redacted from API responses and logs.
- **Hot reload:** the config file is polled every second; valid changes are
  applied without a restart — API token immediately, detection/tracking/
  video changes by restarting camera pipelines, and cameras added/removed/
  edited in `[[cameras]]`. Invalid edits are rejected (previous config
  kept, error logged). Not reloadable: `server.host`/`port` and CORS
  origins — those still need a restart.

## API

| Route | Purpose |
| --- | --- |
| `GET /` | Browser preview page (all cameras) |
| `GET /preview/{id}` | MJPEG annotated stream (detection-rate FPS) |
| `GET /api/health` | Service + per-camera status/FPS/inference ms |
| `GET/POST /api/cameras`, `GET/PATCH/DELETE /api/cameras/{id}` | Camera CRUD — see **Camera types (`source_type`)** under Configuration |
| `POST /api/cameras/{id}/start|stop` | Start/stop that camera's pipeline |
| `GET /api/cameras/{id}/detections` | Latest detections with track IDs |
| `GET /api/cameras/{id}/snapshot.jpg` | Latest annotated frame as JPEG |
| `GET /api/cameras/{id}/frame.jpg` | Latest clean (unannotated) frame as JPEG (line editor) |
| `GET /api/cameras/{id}/snapshots` | Saved per-vehicle snapshots (paginated, newest first) |
| `GET /api/cameras/{id}/snapshots/{file}` | Download one saved snapshot |
| `GET /api/v1/...` | All `/api/...` routes also mounted (canonical for mobile clients) |
| `GET /api/v1/openapi.json` | OpenAPI 3 spec (`docs/openapi.json`) |
| `GET /api/cameras/{id}/counts?period=hour\|day\|month&from&to&direction&line_id` | Aggregated counts (Asia/Manila buckets) |
| `GET /api/rtsp/devices` | Published MediaMTX streams for the mobile Add Camera picker (`[mediamtx]` config) |
| `GET/PUT /api/cameras/{id}/lines` | Counting lines |
| `GET/PUT /api/cameras/{id}/focus` | Detection focus area (normalized box, `null` = whole frame); detections outside are ignored |
| `GET/PUT /api/settings` | Runtime display settings (`show_lines`) |
| `GET /api/events?camera_id&class&direction&from&to&limit&offset` | Crossing events (newest first) |
| `WS /ws/cameras/{id}` | Live detection JSON per processed frame |

## Deviations from PLAN.md (deliberate, simpler stacks)

| Plan | Here | Why |
| --- | --- | --- |
| GStreamer (`gstreamer-app`) | `ffmpeg` subprocess → raw BGR24 pipe (`src/video.rs`) | Same RTSP/decode/reconnect behaviour, no native binding build |
| OpenCV overlay/JPEG | Pure-Rust drawing + `image` JPEG (`src/overlay.rs`) | No libclang/OpenCV build; tiny built-in bitmap font for labels |
| PostgreSQL + SQLx | SQLite (rusqlite, bundled) same tables (`src/storage.rs`) | Zero-server storage, counts survive restarts |
| Cargo workspace, 8 crates | One crate, modules per concern | Less boilerplate; split later if it ever hurts |
| ByteTrack crate (`trackforge`) | In-tree ByteTrack-style tracker (`src/tracking.rs`) | Constant-velocity prediction + two-stage IoU + time-based expiry, unit-tested |

Everything else follows the plan: latest-frame slot between decode and
inference, inference on a dedicated thread per camera, bounded storage
queue (a full queue drops + logs events instead of stalling detection),
tracker/counter reset with a new session id on reconnect, per-camera
failure isolation.

## Verification performed

- `cargo test` — 20 unit tests: YOLOX decode against a known anchor,
  cross-class NMS, tracker ID stability/low-stage/expiry, counter dead-zone
  and direction, Manila bucket math, SQLite persistence/aggregation,
  overlay JPEG encoding, URL redaction, config/source validation.
- End-to-end on a generated clip of a real bus photo panned across the
  frame: detected and tracked at 10 FPS (~16 ms inference on this machine),
  one crossing counted and readable via `/counts` after a restart, MJPEG
  preview and snapshot JPEGs streamed, WebSocket messages received,
  auth 401s, camera CRUD/start/stop and multi-camera operation exercised.
  Note YOLOX-Tiny calls that cropped bus a "truck" — expect class noise
  from Tiny; check accuracy on your camera footage before trusting counts.
- `nix build` succeeds; the wrapped binary runs without a dev shell.

Not yet verified: a real MediaMTX/phone RTSP stream (no camera attached to
the dev machine) and V4L2 input — both go through the same ffmpeg pipeline
as the tested file source, but test them on your hardware first.

## Layout

```
src/main.rs      bootstrap: config, DB worker, cameras, server
src/config.rs    TOML config + source validation
src/types.rs     Frame/Detection/BBox/CountingLine/CrossingEvent
src/video.rs     ffprobe + ffmpeg ingest, reconnect/stall handling
src/detect.rs    YOLOX preprocess/decode/NMS, ort session
src/tracking.rs  ByteTrack-style tracker
src/counting.rs  dead-zone line counter
src/overlay.rs   box/label drawing, JPEG encode
src/storage.rs   SQLite schema and queries
src/camera.rs    per-camera inference thread + shared state
src/api.rs       Axum routes, auth, MJPEG, WebSocket
mobile/          Flutter app (Android/iOS/web)
config/default.toml   flake.nix   models/ (download above)
```
