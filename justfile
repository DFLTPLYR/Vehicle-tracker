# Re-enter the Nix dev shell automatically when invoked outside it.
devsh := if env_var_or_default("IN_NIX_SHELL", "") == "" { "nix develop --command" } else { "" }

# Build the backend release binary (target/release/car-counter)
build-backend:
    {{devsh}} cargo build --release

# Build the Android release APK and copy it to ./vehicle-tracker-android.apk
build-mobile:
    {{devsh}} bash -euo pipefail -c 'cd mobile && flutter pub get && flutter build apk --release && cp build/app/outputs/flutter-apk/app-release.apk ../vehicle-tracker-android.apk'

# Run the backend server (optionally: just run path/to/config.toml)
run config='config/default.toml':
    {{devsh}} cargo run --release -- {{config}}

# Run the Flutter app on a connected phone/emulator
run-mobile *args:
    {{devsh}} bash -euo pipefail -c 'cd mobile && flutter run {{args}}'

# Run backend and mobile tests
test:
    {{devsh}} cargo test
    {{devsh}} bash -euo pipefail -c 'cd mobile && flutter test'

# Open a shell with both toolchains
dev:
    nix develop
