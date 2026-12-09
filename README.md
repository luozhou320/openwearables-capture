# Asthlete

**Asthlete** is an Android capture app for asthma exercise-challenge (running PFT) research. It drives four wearable sensor chains from a single phone in one synchronized session, and guides the operator through the exercise protocol with timers and one-tap event marks.

Supported device chains (recorded simultaneously, per-sample timestamps preserved where the hardware provides them):

| Device | Streams |
|---|---|
| OpenEarable earbuds × 2 (left + right, separately) | IMU, PPG, barometer, temperature, in-ear + outer microphones |
| Polar H10 chest strap | ECG (~130 Hz), ACC (~200 Hz), heart rate (1 Hz) |
| ElasTech breathing belt | Chest stretch (~20 Hz), respiration rate |
| Session clock | Phone-side elapsed-time anchor written throughout the session |

## Key features

- **One-session multi-device capture** — both earbuds, H10, and the breathing belt in a single recording, with a shared session timeline.
- **Guided protocol cockpit** — live heart rate as %HRmax (estimated from the participant's age), target-HR hold timer (6 min), recovery timer with automatic 5/10/15-minute marks.
- **One-tap event marks** — Cough, Wheeze, Dyspnea, Auscultation, Device adjustment, Exercise start/end. Marks are timestamped into the recording; customize and reorder them in Settings → Event marks.
- **Participant & visit profiles** — recordings are organized as participant → visit → run, and the Data tab filters by both.
- **Disconnect resilience** — every device-link startup stage has a timeout with automatic retry and controlled reconnect; the disconnect reason is recorded into the session log. OpenEarable SD-session recording keeps going on the earbud SD card even if the BLE preview drops, and is harvested after the run.
- **Live Data dashboards** — per-device sensor views, including raw ECG/ACC waveforms for the H10.
- **Demo replay** — try the full capture flow with synthetic data, no hardware required.
- **Bilingual UI** — English by default; switch to 简体中文 in Settings → Language.

## Screens

Bottom navigation has four tabs:

- **Capture** — device connections, participant/visit selection, protocol timers, device-status grid, recording start/stop.
- **Data** — recordings list with participant/date filters, share (bundles the recording folder), delete.
- **Live** — live sensor dashboards per connected device.
- **Settings** — participant profiles, event marks, language, diagnostic logs, about.

## User manual

### 1. Set up a participant

Settings → Participant → add the participant (name/ID and birth date; the app estimates HRmax from age). Start or resume a visit for that participant. Participants can also be created when starting a recording.

### 2. Connect the devices

Open **Capture → Connect Devices** and connect each chain (one tap each; the app scans and connects automatically):

- **OpenEarable earbuds** — wear both earbuds, then connect Left and Right. Open each earbud's detail page for status and per-ear microphone gain controls.
- **Polar H10** — moisten the electrodes, wear the strap, then tap Connect Polar H10. If you previously paired the H10 through the phone's system Bluetooth or another app, disconnect that first: Asthlete talks to the H10 through the Polar SDK directly and cannot record while a standard BLE connection holds the device.
- **ElasTech belt** — power the belt on, then tap Connect ElasTech.

The status grid shows every expected input. When everything is green, the app reports **All inputs ready**.

### 3. Start a recording

Select the participant (and visit), then **Start when ready**. The app prepares all streams; the recording begins once data is flowing.

### 4. During the recording

- The cockpit shows total recording time, live HR (%HRmax), and the protocol timers: start the **target-HR hold timer** when the participant reaches target HR (it announces the 6-minute hold), and the **recovery timer** afterwards (automatic marks at 5/10/15 min).
- Tap **event marks** (Cough, Wheeze, …) whenever something worth annotating happens — each mark is written into the recording with its exact time.
- You can minimize the app; a persistent indicator shows that recording continues, and tapping it returns to the session screen.
- **Stop** by holding the stop button, then confirm.

### 5. After the recording

The recording appears under **Data**, named like `OpenWearables_Recording_P001-V01-R01_<timestamp>`. Filter by participant or date, share a recording to export it (the folder is bundled for transfer), or delete it. Each recording folder contains:

- `session.json` — metadata: participant, visit, HRmax, event marks, timing events, device status.
- one CSV per sensor stream — time columns include the shared session clock and, where available, per-sample device timestamps.
- WAV audio per microphone stream.

### 6. Demo replay

On the Capture page you can turn on **Demo replay** to run the whole flow — cockpit, timers, marks, recording — with synthetic data. It is marked `DEMO · SYNTHETIC` and turns itself off when real devices connect. Use it to train operators or verify the protocol without hardware.

### 7. Troubleshooting

- **"Connected" but no data** — the live dashboard shows which startup stage the device is in and any failure reason. Tap Disconnect and connect again; the startup path retries automatically with timeouts.
- **A device drops mid-recording** — the app retries and reconnects on its own and logs the disconnect reason; for the earbuds, the SD-session keeps recording independently, so reconnect before stopping to harvest the SD data cleanly.
- **Something looks wrong** — Settings → Log files to view/share diagnostic logs.

## Build from source

- Flutter **3.47.4** (`flutter --version`; other versions are untested)
- Android SDK + a connected phone, then:

```bash
flutter pub get
flutter build apk --debug   # or: flutter run
```

- Installed package id: `edu.kit.teco.openWearable.research`
- The app is a single build flavor — no side-by-side install flag is needed.

### Branches

| Branch | Purpose |
|---|---|
| `redesign/dark-instrument` | Main development line (default) |
| `feat/session-clock-elastech-monitor` | Pre-redesign stable baseline, kept for reference |
| `feat/research-capture` | Research-capture history |
| `main` | Upstream OpenEarable baseline |

## Acknowledgements

Asthlete is built on the [OpenWearables](https://openwearables.com) / [OpenEarable](https://openearable.com) open-source platform — many thanks to the OpenEarable team and the original app ([github.com/OpenEarable/app](https://github.com/OpenEarable/app)), which this repository extends. The vendored OpenEarable Flutter library lives in [`open_wearable/third_party/open_earable_flutter/`](./open_wearable/third_party/open_earable_flutter/).
