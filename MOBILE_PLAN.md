# Mobile App Plan

Status: **M1+M2 implemented** in `mobile/` (Flutter;
Android/iOS/web scaffolds, `flutter analyze` clean of errors,
`flutter test` and `flutter build web` pass). M3 is partially in
(start/stop buttons). The backend (this repo) is done and exposes a
complete API; the mobile app lives in `mobile/` and is a pure API client.

## Recommended stack

- **Flutter** (single codebase for Android + iOS, good streaming/WS support).
- State/network: `dio`/`http` for REST, `web_socket_channel` for live
  detections, `flutter_secure_storage` for the API token.
- Preview: MJPEG via a streaming `http` response parsed into frames
  (or `flutter_mjpeg`). The backend preview runs at detection FPS
  (5–10), which is fine for a monitor view.

## Backend gaps to close first

1. **API versioning** — ✅ done: every legacy `/api/...` route is also
   mounted at `/api/v1/...`, and the contract is served as OpenAPI at
   `/api/v1/openapi.json` (source: `docs/openapi.json` in the backend repo).
2. **Snapshot gallery endpoint** — ✅ done: `GET /api/v1/cameras/{id}/snapshots`
   (paginated, newest first) and `GET /api/v1/cameras/{id}/snapshots/{file}`
   serve the files saved under `data/snapshots/{camera}/`.
3. Preview/WS auth for native clients is fine as-is: send
   `Authorization: Bearer …` for REST, `?token=` for preview/WebSocket.

## Phases

### M0 — API readiness (backend, small)
- `/api/v1` aliases + OpenAPI generation. ✅
- Snapshot list/download endpoints (above). ✅
- Verify behaviour over LAN from a real phone (host `0.0.0.0`, token set). ⏳

### M1 — Viewer app (read-only) ✅ implemented
- Server config screen: base URL + token (QR code for URL/token encoding
  is a nice-to-have; manual entry first).
- Camera list from `GET /api/cameras/` (status, FPS, last seen).
- Live preview per camera (`/preview/{id}`) with detection overlay
  already burned in by the backend.
- Live detections overlay/list via `WS /ws/cameras/{id}` (reconnect with
  backoff; show connection state).
- Camera detail: today's counts (`/counts?period=hour|day`), recent
  events list (`/api/events`).

### M2 — History & evidence ✅ implemented
- Counts screen: hourly/daily charts per camera/class/direction.
- Snapshot gallery: browse saved per-vehicle images, tap for full frame,
  filter by camera/time.
- Event history with filters (class, direction, time range, pagination).

### M3 — Management & alerts — start/stop done; CRUD + line editor pending
- Camera CRUD from the app (`POST/PATCH/DELETE /api/cameras`, start/stop).
- Counting-line editor: view lines overlaid on a snapshot; editing
  coordinates on touch is fiddly — start with numeric relative
  coordinates (0.0–1.0), drag handles later if needed.
- Foreground alerts for new crossings via the WebSocket (no push
  infrastructure; background push via FCM/APNs is a separate later phase
  and probably unnecessary for a LAN deployment).

### M4 (optional, separate) — Phone as camera source
- Already possible today without an app: Larix publishes RTSP to
  MediaMTX and the backend consumes it. Building streaming *into* our
  app (camera capture → RTSP/WebRTC publish) only if Larix's watermark/
  UX becomes a problem.

## Out of scope / decisions

- No cloud account system: the token model matches a single-site LAN
  deployment. Multi-site/user accounts would be a backend feature first.
- Server discovery: manual IP entry for v1; mDNS/Bonjour advertisement
  from the backend is a possible later convenience.
- Offline mode: none — the app is a live monitor for a local server.
