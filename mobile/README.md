# vehicle-tracker-mobile

Flutter viewer/monitor app for the [car-counter](../) backend.
See `../MOBILE_PLAN.md` for the plan.

## Run

Needs the backend reachable on your LAN with auth configured, e.g. in
the backend's `config/default.toml`:

```toml
[server]
host = "0.0.0.0"
api_token = "pick-a-secret"
```

```bash
flutter pub get
flutter run          # emulator/device; enter backend URL + token in settings
flutter build apk --release   # Android APK
```

From the repo root on NixOS, `just build-mobile` (or `just run-mobile`)
sets up Flutter, Java 17 and the Android SDK via `flake.nix`.

The `.github/workflows/android-apk.yml` workflow builds and tests the app on
pushes touching `mobile/`, and uploads `vehicle-tracker-android-apk` from the
Actions tab. The release APK is currently signed with the debug key.

Default server URL preset is `http://192.168.1.3:8080` — change it in
the app's settings (gear icon) to your server's LAN address. For the full
Windows server + firewall + phone setup, see the root `README.md` section
"Windows server to mobile (LAN)".

Features:
- **Home** — large "Cars IN / Cars OUT today" counters (forward = IN,
  reverse = OUT; swap in `lib/format.dart` if a camera line is reversed),
  per-camera totals, vehicle-type breakdown, history timeline, plus a
  sound/vibration banner when a new crossing is detected.
- **Cameras** — camera list with live status, **Add camera** form (name,
  type, address; saved to the backend via `POST /api/v1/cameras`) with an
  **Available streams** picker populated from MediaMTX (`GET
  /api/v1/rtsp/devices`; tap a stream to fill the form), delete camera with
  confirmation, MJPEG live preview with backend-drawn detection boxes,
  tap-to-zoom full-screen landscape view with pinch zoom, live detections,
  today's counts, recent cars, start/stop (with confirmation).
  Add Camera source types: **RTSP stream** (`rtsp://192.168.x.x:8554/phone/stream`),
  **Secure RTSP stream** (`rtsps://...`), **USB camera** (`/dev/video0` on
  Linux or `video=Integrated Camera` on Windows), **Video capture device**
  (`v4l2`, `/dev/video0`) and **Video file on server**
  (`/path/on/server/video.mp4`).
- **Gallery** — saved per-vehicle snapshots from all cameras in a 2-column
  grid with readable times, per-camera filter and full-screen zoomable
  viewer.
- **Counting-line editor** — Settings → "Edit camera lines" (or "Edit lines"
  on a camera) opens a clean camera frame with draggable lines: drag line
  ends or the middle handle, add/delete lines, rename, and swap IN/OUT
  (arrow shows the IN side). Saves via `PUT /api/v1/cameras/{id}/lines`.
- **Focus box** — in the same editor, add/drag a box over the camera picture
  to limit where cars are counted (vehicles outside are ignored); saved via
  `PUT /api/v1/cameras/{id}/focus`.
- **Elder-friendly UI** — high-contrast light theme, larger text by
  default, optional "Larger text" switch in Settings, plain-language
  labels/errors and friendly times.
