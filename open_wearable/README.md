# OpenWearables — Asthlete Research Fork

Multi-sensor capture app for the asthma exercise-challenge study, built on the OpenWearables (OpenEarable) platform. One Android app records, in a single session:

- **OpenEarable earbuds** (left + right): IMU, PPG, barometer, temperature, microphone
- **Polar H10** chest strap: ECG, ACC, heart rate (via Polar BLE SDK)
- **ElasTech** breathing belt: rib-cage stretch + respiration rate (custom BLE integration)

## Branches

| Branch | Purpose |
|---|---|
| `redesign/dark-instrument` | **Main development line** (default) — current capture app |
| `feat/session-clock-elastech-monitor` | Pre-redesign stable baseline, kept for reference |
| `feat/research-capture` | Research-capture history |
| `main` | Upstream OpenEarable baseline |

## Build

- Flutter **3.47.4** (pin via `flutter --version`; other versions untested)
- Android SDK + a connected device, then:

```bash
flutter pub get
flutter build apk --debug
# or: flutter run
```

- Installed package id: `edu.kit.teco.openWearable.research` (single build flavor; no side-by-side flag needed)
- App language: English UI with a Settings → Language switch to Simplified Chinese

## Structure notes

- `third_party/open_earable_flutter/` — vendored OpenEarable Flutter library (BLE manager, wearables); modified in-tree
- `android/app/src/main/kotlin/edu/kit/teco/openwearables/PolarSdkBridge.kt` — Polar SDK bridge (H10 stream startup, timeouts, auto-retry)
- `handoff.md` — rolling engineering log of the research fork (2026-12 onward)
- Upstream remote: https://github.com/OpenEarable/app

---

# OpenWearables App Module

This folder contains the main Flutter app for the repository.

For the primary project overview, setup instructions, and documentation links, see the [root README](../README.md).
