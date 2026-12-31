# Rust Vehicle Detection Backend: Development Plan

## 1. Project Overview

Build a standalone, lightweight vehicle detection backend using Rust and YOLOX-Tiny.

The backend processes live video streams, detects vehicles, tracks their movement, counts traffic, and exposes results through an API for future mobile and web applications.

### Initial Objective

Create a working prototype that:

- Connects to an RTSP camera stream.
- Extracts video frames.
- Runs YOLOX-Tiny object detection.
- Identifies vehicles.
- Draws bounding boxes around detected vehicles.
- Displays annotated video in a browser.

The system runs locally on NixOS and requires no paid cloud services. The detection model is free for business use (see section 2).

---

## 2. Model Licensing

This project is for a small business, so it uses YOLOX (Apache-2.0), which allows commercial, closed-source use without a fee. YOLO11 was dropped because Ultralytics requires a paid license for closed-source business use.

If you distribute the software or model outside the business, include the Apache-2.0 license, keep the copyright and attribution notices, and mark any YOLOX files you changed. Check the licenses of all other components before shipping.

---

## 3. Overall Architecture

```text
  RTSP camera        Phone camera        USB camera        Video file
       |                  |                   |             (testing)
       +--------+---------+                   |                 |
                |                             |                 |
            MediaMTX                          |                 |
                | RTSP                        | V4L2            |
                +--------------+--------------+-----------------+
                               |
                    VIDEO INGESTION (GStreamer)
                               |
                      latest-frame slot
                               |
              DETECTION (ONNX Runtime + YOLOX)
                               |
                        Postprocessing
                               |
                     TRACKING (ByteTrack)
                               |
                  COUNTING (lines, direction)
                               |
          +--------------------+--------------------+
          |                    |                    |
      PostgreSQL           Axum API           Overlay + MJPEG
     (event storage)    (REST, WebSocket)     (browser preview)
                               |
                        Mobile / Web App
```

Notes:

- The class (car, motorcycle, bus, truck) comes from the detector. No separate classification stage is needed.
- MediaMTX can already serve the raw stream to a browser over WebRTC or HLS. Use that to check the camera independently of the Rust code.

---

## 4. Technology Stack

| Component            | Technology                               | Responsibility                       |
| -------------------- | ---------------------------------------- | ------------------------------------ |
| Programming language | Rust                                     | Main backend                         |
| Async runtime        | Tokio                                    | Networking and task coordination     |
| Video ingestion      | GStreamer (`gstreamer`, `gstreamer-app`) | RTSP and video decoding              |
| AI inference         | ONNX Runtime (`ort`)                     | Running YOLOX                        |
| Detection model      | YOLOX-Tiny                               | Vehicle detection                    |
| Image processing     | OpenCV                                   | Letterboxing, drawing, JPEG encoding |
| Object tracking      | ByteTrack                                | Maintaining vehicle IDs              |
| API                  | Axum                                     | REST API, WebSocket, preview         |
| Database             | PostgreSQL                               | Persistent storage                   |
| Database integration | SQLx                                     | Queries and migrations               |
| Logging              | tracing                                  | Diagnostics and monitoring           |

### `ort` version

`ort` 2.x is still a release candidate. Pin the exact version (for example `=2.0.0-rc.13`, which targets ONNX Runtime 1.28) and upgrade deliberately.

### ByteTrack implementation

Evaluate an existing Rust crate such as `trackforge`, which documents a ByteTrack implementation. Hide it behind a project trait so it can be replaced. If it does not fit, port ByteTrack (Kalman filter plus two-stage IoU matching).

### NixOS development environment

Add a `flake.nix` before writing code. It should provide:

- Rust toolchain, `pkg-config`, and `libclang` (needed to build the OpenCV bindings).
- GStreamer with the base, good, bad, and libav plugin sets. The plugin path must be visible at runtime.
- OpenCV.
- ONNX Runtime from nixpkgs. Use the `ort` `load-dynamic` feature with `ORT_DYLIB_PATH`, and check that the nixpkgs version is compatible with the pinned `ort` version and its `api-*` feature.
- PostgreSQL (from the storage phase).

### Detection model

Model file: `models/yolox_tiny.onnx` (about 20 MB). Download the official pre-exported file; no Python export step is needed.

```bash
curl -fL --create-dirs -o models/yolox_tiny.onnx \
  https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_tiny.onnx
```

Record the file checksum and inspect the input and output shapes before writing the decoder.

If Tiny misses too many vehicles, try `yolox_s.onnx` (640×640 input). It is more accurate but needs much more computing power. Keep the input size and decoder configurable so the model can be swapped.

Initial vehicle classes from COCO:

| Class ID | Vehicle    |
| -------- | ---------- |
| 2        | Car        |
| 3        | Motorcycle |
| 5        | Bus        |
| 7        | Truck      |

COCO has no jeepney, tricycle, or multicab class. These vehicles may be missed or counted as another class, so early per-class counts will be skewed. Start saving sample footage early for later custom training.

---

## 5. Development Phases

## Phase 1: Video Ingestion

**Goal:** Receive decoded frames from MediaMTX in Rust.

Existing RTSP stream:

```text
rtsp://127.0.0.1:8554/phone/stream
```

Tasks:

- [ ] Create the Cargo workspace and `flake.nix`.
- [ ] Connect with `rtspsrc` over TCP.
- [ ] Decode frames (check which codec the phone sends, H.264 or H.265).
- [ ] Convert to BGR and deliver through `appsink` with `max-buffers=1 drop=true`.
- [ ] Handle errors, end-of-stream, and silent stalls (no frames for N seconds).
- [ ] Reconnect automatically with capped backoff.
- [ ] Read camera sources from configuration.
- [ ] Support a looping video file as a repeatable test source.

Deliverable: An application that receives the phone feed, logs resolution and frame rate, saves a snapshot on request, and survives a disconnect. No AI and no browser preview yet.

## Phase 2: YOLOX Inference

**Goal:** Detect vehicles in individual frames.

Tasks:

- [ ] Load the model once and initialize ONNX Runtime.
- [ ] Resize to fit 416×416, keeping aspect ratio, place at the top-left, and pad the rest with gray (114).
- [ ] Keep BGR order and raw 0–255 values, and build a `[1, 3, 416, 416]` float tensor.
- [ ] Run inference on a dedicated thread, not on Tokio worker threads.
- [ ] Decode the output, `[1, 3549, 85]`: four box values, one objectness score, and 80 class scores. Apply grid offsets for strides 8, 16, and 32: center = (raw + grid) × stride, size = exp(raw) × stride.
- [ ] Score each class as objectness × class score.
- [ ] Filter to vehicle classes and apply the confidence threshold.
- [ ] Apply non-maximum suppression across the vehicle classes, so one vehicle is not reported as both car and truck.
- [ ] Divide boxes by the resize ratio and clamp them to the frame.
- [ ] Compare results on test images with the official YOLOX ONNX Runtime demo.

Example output (`x` and `y` are the top-left corner in source-frame pixels):

```json
{
  "camera_id": "camera-01",
  "frame_timestamp": "2026-12-31T13:00:00.200+08:00",
  "frame_width": 1280,
  "frame_height": 720,
  "detections": [
    {
      "class": "car",
      "confidence": 0.94,
      "bbox": { "x": 120, "y": 80, "width": 230, "height": 140 }
    }
  ]
}
```

Deliverable: An inference engine that returns vehicle detections matching the reference output within a small tolerance.

## Phase 3: Live Visual Detection

**Goal:** Display detected vehicles on live video.

Tasks:

- [ ] Draw boxes, class labels, and confidence with OpenCV.
- [ ] Show detection FPS and inference latency.
- [ ] Serve an MJPEG preview at `GET /preview/{camera_id}` (a minimal Axum server).
- [ ] Encode each JPEG once and share it between viewers.
- [ ] Make sure a slow viewer cannot stall ingestion or inference.

In version 0.1 the preview shows only frames that went through inference, so it runs at the detection rate. A smoother 10–15 FPS preview can draw the latest boxes on newer frames later; boxes will trail moving vehicles slightly.

Deliverable: A browser-accessible live preview with detection overlays.

## Phase 4: Vehicle Tracking

**Goal:** Keep an ID on each vehicle across frames.

Tasks:

- [ ] Integrate ByteTrack.
- [ ] When tracking is on, pass the tracker low-score detections too (down to about 0.10). ByteTrack's second matching stage depends on them, so filtering at 0.40 first defeats it.
- [ ] Start new tracks only from high-score detections.
- [ ] Define track expiry in time, not frame count, so it survives FPS changes.
- [ ] Reset tracker state after a stream reconnect.
- [ ] Raise the detection rate to 10 FPS or more if hardware allows. At 5 FPS, fast vehicles move far between frames and IDs switch more often.

Deliverable: Vehicles keep their IDs while crossing the field of view.

ByteTrack is not permanent re-identification. IDs may change after interruptions and restart from zero with the application.

## Phase 5: Vehicle Counting

**Goal:** Count vehicles crossing virtual lines.

Tasks:

- [ ] Configure counting lines per camera in coordinates relative to frame size.
- [ ] Test crossing with the bottom-center point of each box.
- [ ] Determine crossing direction.
- [ ] Count each track once per line, with a small dead zone to stop jitter double counts.
- [ ] Separate counts by class, using the most frequent class seen for the track.
- [ ] Produce hourly and daily totals in the local time zone (Asia/Manila).
- [ ] Measure accuracy against a manual count of recorded footage.

Example:

```json
{
  "camera_id": "camera-01",
  "period_start": "2026-12-31T13:00:00+08:00",
  "period": "hour",
  "direction": "inbound",
  "counts": { "car": 24, "motorcycle": 42, "bus": 3, "truck": 8 }
}
```

Deliverable: A counting engine with a measured error rate.

## Phase 6: Database Integration

**Goal:** Persist crossings and traffic statistics.

Technology: PostgreSQL + SQLx, with versioned migrations.

| Table             | Columns                                                                                            |
| ----------------- | -------------------------------------------------------------------------------------------------- |
| `cameras`         | id, name, source_url, source_type, status, created_at                                              |
| `counting_lines`  | id, camera_id, name, x1, y1, x2, y2                                                                |
| `crossing_events` | id, camera_id, line_id, session_id, tracking_id, vehicle_class, direction, confidence, occurred_at |
| `vehicle_counts`  | camera_id, line_id, vehicle_class, direction, bucket_start, count                                  |

Rules:

- Store one event per crossing, not one row per detection per frame.
- `session_id` distinguishes tracking IDs reused after a restart or reconnect.
- Use `timestamptz`. Make `vehicle_counts` unique on every column except `count`.
- Index events by camera and time, and set a retention period.
- Write to the database from a separate task through a bounded queue, so a slow or stopped database does not stop detection. Log any dropped events.
- Keep camera passwords out of logs and API responses.

Deliverable: Counts that survive an application restart.

## Phase 7: Backend API

**Goal:** Make the system accessible to external applications.

| Method   | Endpoint                       | Purpose                               |
| -------- | ------------------------------ | ------------------------------------- |
| GET      | `/api/health`                  | Service and camera health             |
| GET      | `/api/cameras`                 | List cameras                          |
| POST     | `/api/cameras`                 | Register camera                       |
| GET      | `/api/cameras/{id}`            | Get camera                            |
| PATCH    | `/api/cameras/{id}`            | Update camera                         |
| DELETE   | `/api/cameras/{id}`            | Remove camera                         |
| POST     | `/api/cameras/{id}/start`      | Start processing                      |
| POST     | `/api/cameras/{id}/stop`       | Stop processing                       |
| GET      | `/api/cameras/{id}/detections` | Latest detections and track IDs       |
| GET      | `/api/cameras/{id}/counts`     | Counts (by period and time range)     |
| GET, PUT | `/api/cameras/{id}/lines`      | Counting lines                        |
| GET      | `/api/events`                  | Crossing events (filtered, paginated) |
| WS       | `/ws/cameras/{id}`             | Live detection updates                |

Axum 0.8 and later use `{id}` for path parameters, not `:id`.

Tasks:

- [ ] Require authentication (at least an API token) on the API, WebSocket, and preview before exposing the server beyond localhost.
- [ ] Accept only expected source URL schemes when registering cameras.
- [ ] Restrict allowed web origins.

Deliverable: An authenticated API ready for a mobile or web application.

## Phase 8: Multiple Cameras

- [ ] Run one ingestion pipeline, tracker, and counter per camera.
- [ ] Share inference workers fairly between cameras.
- [ ] Isolate failures so one camera cannot stop the others.
- [ ] Measure how many cameras the hardware sustains at the target FPS.

---

## 6. Rust Project Structure

```text
vehicle-server/
├── Cargo.toml              # workspace
├── flake.nix
├── config/
│   └── default.toml
├── models/
│   └── yolo11n.onnx
├── migrations/
├── crates/
│   ├── vehicle-core/src/   # shared types, events, config
│   ├── video-source/src/   # rtsp, usb, file
│   ├── detection/src/      # model, preprocess, postprocess
│   ├── overlay/src/        # drawing, JPEG encoding
│   ├── tracking/src/       # ByteTrack wrapper
│   ├── counting/src/       # line counter
│   ├── storage/src/        # database, repositories
│   └── api/src/            # routes, websocket, preview
└── server/
    ├── Cargo.toml
    └── src/main.rs
```

Each crate has its own `Cargo.toml` and `src/lib.rs`. Create a crate only when its phase starts. Version 0.1 needs `vehicle-core`, `video-source`, `detection`, `overlay`, `api`, and `server`.

---

## 7. Initial Configuration

Example `config/default.toml`:

```toml
[detection]
model = "./models/yolox_tiny.onnx"
input_size = 416
confidence_threshold = 0.40
nms_iou_threshold = 0.45
max_fps = 5

[tracking]
enabled = false
low_score_threshold = 0.10
max_lost_ms = 2000

[video]
reconnect = true
transport = "tcp"
stall_timeout_seconds = 5
max_backoff_seconds = 10

[server]
host = "127.0.0.1"
port = 8080

[[cameras]]
id = "camera-01"
source_type = "rtsp"
url = "rtsp://127.0.0.1:8554/phone/stream"
```

The server listens on localhost only. To view the preview from another device before authentication exists, set `host = "0.0.0.0"` on a trusted network only.

---

## 8. Performance Considerations

| Setting              | Starting Value                        |
| -------------------- | ------------------------------------- |
| Model                | YOLOX-Tiny                            |
| Input resolution     | 416×416                               |
| Detection frequency  | 5 FPS (10+ for tracking and counting) |
| Confidence threshold | 0.40                                  |
| Camera sources       | 1                                     |
| Processing device    | CPU                                   |
| Preview              | Same as detection rate at first       |

1. Load the model once.
2. Keep only the newest frame between decoding and inference.
3. Use bounded queues everywhere.
4. Avoid unnecessary image copies.
5. Separate decoding, inference, and JPEG encoding.
6. Set ONNX Runtime thread counts explicitly and benchmark them.
7. Add GPU acceleration only when measurements show a need.
8. Monitor memory, inference latency, end-to-end delay, dropped frames, and FPS.

---

## 9. Development Roadmap

| Version | Features                                   | Phases |
| ------- | ------------------------------------------ | ------ |
| 0.1     | RTSP ingestion, detection, live preview    | 1–3    |
| 0.2     | ByteTrack tracking                         | 4      |
| 0.3     | Virtual line counting                      | 5      |
| 0.4     | PostgreSQL storage                         | 6      |
| 0.5     | REST and WebSocket API with authentication | 7      |
| 0.6     | Multiple cameras                           | 8      |
| 0.7     | Mobile application integration             |        |
| 0.9     | Custom Philippine vehicle classes          |        |
| 1.0     | Production traffic monitoring backend      |        |

---

## 10. Version 0.1 Checklist

- [ ] Create the Cargo workspace and `flake.nix`.
- [ ] Download the model and record its checksum.
- [ ] Connect to MediaMTX and extract frames with GStreamer.
- [ ] Reconnect after disconnects and stalls.
- [ ] Load the model with `ort`.
- [ ] Preprocess, run inference, and decode vehicle detections.
- [ ] Draw bounding boxes with OpenCV.
- [ ] Serve the annotated MJPEG preview.
- [ ] Display detection FPS and inference time.

### Success Criteria

Targets are starting proposals; adjust them after the first benchmarks.

1. The backend connects to the phone's RTSP stream.
2. It runs for one hour without crashing or steadily growing memory.
3. It sustains at least 5 detection FPS on the target machine.
4. Preview delay stays under 1 second and does not grow over time.
5. On test clips from the real camera location, the share of hand-counted vehicles detected is acceptable to the business (set the figure before testing).
6. The annotated video is viewable in a browser.
7. After the camera returns, video resumes within 15 seconds without a restart.

---

## 11. Future Improvements

- Custom training for jeepneys, tricycles, multicabs, and other Philippine vehicle categories.
- GPU acceleration.
- WebRTC preview for lower delay.
- Camera management dashboard.
- Traffic density estimation and historical reports.
- Mobile camera streaming.
- User accounts and remote camera management.

Before recording public roads or keeping footage, check your obligations under the Data Privacy Act of 2012 (RA 10173), since faces and plate numbers may be captured.

---

## Final Development Strategy

Build the system incrementally. First priority:

```text
RTSP → GStreamer → YOLOX-Tiny (ONNX Runtime) → OpenCV → Annotated preview
```

Do not add tracking, counting, database storage, or mobile integration until this pipeline meets the version 0.1 success criteria.
