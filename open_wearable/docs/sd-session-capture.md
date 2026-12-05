# Collect earbud SD files with the phone session

## App workflow — research.16

1. Connect the earbuds in Devices, attach the ElasTech USB receiver and connect H10. LE Audio pairing is not required for SD recording.
2. In Sensors → Configure, choose the sensors and sampling rates. Enable **Record to SD card** for microphones (the normal firmware records inner and outer together). Enable Bluetooth streaming only where you want live preview and the selected rate supports it. All existing rate choices remain available. Applying an SD target can begin a pre-session file; Recorder finalizes that file before assigning the new session prefix.
3. In Recorder, select the participant/visit and press **Start Recording**. The app uses the selected settings, closes any earlier SD file, assigns a unique participant/visit/recording + time + side prefix, prepares clock mappings, then starts SD and phone capture. Enabled earbud sensors are stored on SD; their BLE samples are not also written to phone CSV. The app-local microphone source is preview-only while this SD workflow is active, so no LE Audio WAV is exported.
4. Press **Stop Recording**. The app explicitly clears SD flags on both ears, checks configuration readback, and finalizes phone files. BLE preview and chosen sampling rates are retained. Choices remain selected for the next session; changing a sensor to Off explicitly excludes it from the next recording. Settings and prefixes are locked during session startup, recording and stopping.
5. If SD stop is unconfirmed (for example after a Bluetooth disconnection), reconnect and stop the earbud recording before removing its SD card. Power off the earbud before removing the card. A configuration confirmation is not confirmation of file integrity; inspect the exported files in the first hardware trial.

`session.json.configuration.external_recordings` stores each ear's prefix, selected rates, preview settings and final command status. `research_observations.csv` retains SD command bounds, connection events and read-only clock measurements. It contains the phone-side belt/H10 observations, not duplicated earbud BLE sensor samples. Each device still has its own sampling clock; these records support software alignment and do not establish a measured cross-device timing error. The existing `align_session.py` does not yet decode SD `.oe` files.

## File collection

The phone records ElasTech and Polar H10. Each earbud records its own original `.oe` files on its SD card. The app saves the expected earbud filename prefixes in `session.json` under `configuration.external_recordings`.

After stopping recording and exporting the phone session, copy both SD cards to separate folders on the computer. Keep every split file bearing the session prefix. Run:

```sh
python3 tools/collect_sd_recordings.py /path/to/phone-session /path/to/left-sd /path/to/right-sd
```

The helper needs Python 3.10 or newer and no extra packages. It recursively finds matching `.oe` files, copies them into `phone-session/earable_sd/left/` and `phone-session/earable_sd/right/`, and verifies each copy with SHA-256. Devices without a known side use a safe device-specific folder. The source files and `session.json` remain unchanged.

`collected_sd_manifest.json` records relative destinations, original basenames, checksums, sizes, and the app device associated with each prefix. It contains no source-directory paths. Association uses the saved prefix only; it does not verify hardware identity or decode file headers.

- Exit code **0**: at least one file for every expected prefix is present and verified.
- Exit code **1**: some expected recordings are missing; available recordings were collected and the missing entries are listed.
- Exit code **2**: invalid metadata, a conflicting file, a symlink, or another collection error.

It is safe to rerun the command: identical copies are retained, and different content is never overwritten. You can collect one ear first and add the other later; previously collected files are checked again. Missing split files cannot be detected unless they are supplied, so “all expected prefixes collected” does not mean the SD recording is complete.

This step groups the files into one experiment folder. Copy verification does not establish sampling synchronization, actual sensor rates, successful SD flushing, or a shared hardware clock. Any time alignment remains a separate analysis using the recorded timing evidence.

Expected metadata example:

```json
{
  "configuration": {
    "external_recordings": [
      {
        "device_id": "EAR-L",
        "device_name": "OpenEarable left",
        "side": "left",
        "filename_prefix": "P001_V01_R01_L_",
        "filename_pattern": "P001_V01_R01_L_*.oe",
        "storage": "earbud_sd",
        "sensors": [],
        "file_write_verified": false
      }
    ]
  }
}
```

Use distinct prefixes for each device and session. Prefixes may contain letters, digits, `_`, `-`, and `.`, must start with a letter or digit, and must not overlap (one must not be the beginning of another).

## Release verification — 2026-11-16

- App version: `1.6.0-research.16`, Android version code `757900`; package `edu.kit.teco.openWearable.research.h10`.
- APK: `build/app/outputs/flutter-apk/openwearables-research.16-sd-session.apk`, 200,680,558 bytes.
- SHA-256: `bfd205e09f6c4b842fd779cc5c9bf987518468809cf092f738fd6b0edfbd4de9`.
- Signature verified and matches research.15: certificate SHA-256 `ca3650ac3db56e8ddb8b1f0f2f37910fa7d4d562ec10b99b305af12331267961`.
- Checks: Flutter 208 tests, vendored SDK 96 tests, Python alignment/collection 20 tests passed. Targeted static analysis has no issues.
- S24 Ultra: covered the previous installation using `adb install -r` (data preserved); installed version verified; cold launch returned `Status: ok` and the app process remained running. No active recording service was present before installation.
- Not yet validated on hardware: SD file contents/continuity at chosen rates, simultaneous inner/outer tracks in both ears, long-run behavior, and measured cross-device timing accuracy. No recording was started automatically during installation.
