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

The `.github/workflows/android-apk.yml` workflow builds and tests the app on
pushes touching `mobile/`, and uploads `vehicle-tracker-android-apk` from the
Actions tab. The release APK is currently signed with the debug key.

Default server URL preset is `http://192.168.1.3:8080` — change it in
the app's settings (gear icon) to your server's LAN address. For the full
Windows server + firewall + phone setup, see the root `README.md` section
"Windows server to mobile (LAN)".

Features:
- **Cameras** — camera list with live status, MJPEG live preview with
  backend-drawn detection boxes, live detections over WebSocket,
  per-camera hourly/daily counts, recent crossing events, start/stop.
- **Dashboard** — analytics across all cameras: total crossings,
  breakdown by vehicle class, hourly/daily timeline bars, per-camera
  totals (pull to refresh).
- **Gallery** — saved per-vehicle snapshots from all cameras in one grid
  with a per-camera filter and full-screen viewer.
