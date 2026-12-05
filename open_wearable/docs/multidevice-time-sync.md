# Three-device capture timing — research.15

**2026-11-18 update — Smart-H BLE session input:** ElasTech live preview and formal phone sessions now share one fixed-name `Smart-H` BLE controller; USB is retained only as a reference implementation and is no longer the main UI/session input. Formal rows retain raw notification bytes, native host receipt timestamps, notification/frame positions and connection segment. Multiple frames in one notification share its receipt time. These additions preserve provenance but do not add a device sample clock or hardware sequence, so `hardware_shared_clock=false` and `cross_device_accuracy_us=null` remain unchanged.

**2026-11-16 update — research.16:** the current native OpenEarable workflow saves earbud sensors and dual-microphone audio to earbud SD only; BLE is used for preview and clock measurements. ElasTech and H10 remain in the phone session. Start/Stop manages the SD flags without changing selected rates, and `configuration.external_recordings` associates SD prefixes with the phone session. Phone readiness excludes SD-only ears, and the app-local WAV recorder is suppressed in this workflow. See [SD session capture](sd-session-capture.md) for current operating instructions and file collection. The LE Audio instructions below document the earlier research.15 workflow, not the current SD setup. SD file decoding/alignment and real-device timing validation remain separate from the file collection helper.

Date: 2026-11-13. Target: Samsung S24 Ultra, OpenEarable 2.0.1 (both ears), ElasTech USB receiver, Polar H10 with official SDK 8.3.0.

This release provides traceable software clock mapping and concurrent acquisition. The devices retain independent sampling oscillators. It does **not** certify a shared hardware sample clock or a measured cross-device accuracy.

## Audit reconciliation

Inputs: the local code/data audit, `analysis/reports/multidevice_time_sync_audit_20261113.md`, and `analysis/reports/sync_audit_20261113/时间同步审计_20261113.md`. These reports were checked against code rather than treated as votes.

| Finding | Implemented treatment | Remaining evidence |
| --- | --- | --- |
| OpenEarable readiness was hard-coded true | True only after acknowledged offset write; failure, timeout, cancellation and disconnect handled | Acknowledgment is not a sampling-accuracy measurement |
| Recording could start during an offset write | Finish preflight and lock writes before sensor recording; protect reconnect and delayed automatic sync | Verify firmware/phone behavior on hardware |
| Clock drift not observed | Read-only four-timestamp probes at session start and about every 30 s; raw T1–T4, RTT, selected offset and dispersion saved | Asymmetric radio latency and sensor timestamp placement remain |
| Unsafe suggestion to periodically write clocks | No clock rewriting during recording; reconnect has a new segment and measure-only probe | Per-segment mapping must remain separate |
| H10 ECG wait blocked ACC startup | Both collectors have independent first-batch watchdogs; SDK still serializes control commands | Actual first-batch latency must be retested |
| H10 delayed warning remained a session error | delayed → receiving clears active warning; historical events retained; genuine failures remain errors | No claim that hardware startup is instantaneous |
| Old connection/run events could corrupt current state | Segment/run identity checks; stale events preserved in a quarantine observation, excluded from active waveform files | Reconnect stress test |
| Requested settings differed from final metadata | Final Polar settings/state snapshot persisted before closing session | Verify actual selected rates from new export |
| Async host anchors produced backward row order | Row uses completed observation time; both Dart bounds and native BOOTTIME/Unix reading retained | Anchor interpolation is conditional between measurements |
| Audio had no sample-time reference | Local record_android fork records BOOTTIME AudioTimestamp, file frame index, actual route/format, segment and errors; final snapshot is read before capture closes | Platform timestamp support and total LE Audio acoustic latency require validation |
| Audio route changes could silently concatenate timelines | Explicit segments and file offsets; suspected overrun or uncertain route boundary invalidates mapping | Public Android API cannot certify no upstream sample loss |
| ElasTech lacks source timestamp/sequence | Original receipt time retained; BLE notification index, raw notification bytes and received frame index recorded, explicitly not hardware sequence | Device/radio/filtering latency and undetectable lost frames remain unknown |
| No reproducible mapping/validation stage | Offline tool creates derived files, conditional mappings and separate training/validation marker residuals | A suitable common physical reference experiment is required |

The first external report overstates ECG/ACC synchronization (<0.5 ms), gives an incorrect ECG rate (130.16 Hz), and attributes the entire ~1 s offset to setLocalTime. This recording gives approximately **129.918 Hz** using the source timestamps. Command delay, clock offset and delivery delay cannot be separated by the existing data. Internal timestamps do not demonstrate cross-modal sampling latency. The second report's belt index reconstruction and fitted residuals are conditional estimates, not proof of hardware sample times or an absolute error bound.

A button press is only an annotation. A speaker API call is not a measured acoustic onset. QRS, cough, motion and breath changes have physical/physiological delays; they must not automatically be treated as simultaneous truth.

## Export schema 4

Original source timestamps and waveform CSV columns are preserved. `research_observations.csv` appends `connection_segment`; ElasTech's `received_sample_index` counts accepted frames only. Do not interpret an entire Polar batch's `elapsed_us` as each sample's acquisition time.

`session.json.synchronization` contains expected input coverage, first/last receipt times, timing warnings, host anchors, latest ear measurements, and audio segment summaries. `all_inputs_first_seen_elapsed_us` means each requested input has delivered at least one observation. For earbuds, readiness is at the device sensor-input level, not certification that every available sensor is enabled. Continuous gaps and sample timing are separate questions.

The Recorder displays waiting inputs, stale inputs and incoming-data state. A three-second freshness threshold is a UI status threshold, not a timing-accuracy tolerance. Starting capture includes startup data; no sample is discarded merely because another stream starts later. Stopping with a requested input never seen produces `completed_with_missing_inputs`.

`hardware_shared_clock` remains false and `cross_device_accuracy_us` remains null. These fields are intentionally not set by successful unit tests or a successful clock-setting command.

Audio: one selected mono WAV is saved. Two BLE earbuds do not establish two independent left/right audio tracks. Requested input and actual Android route are recorded separately. See `third_party/record_android/OPENWEARABLES_FORK.md` for timestamp semantics and invalidation rules.

## Reproducible alignment

Run from the app repository with Python 3. Standard library only:

```sh
python3 tools/align_session.py /absolute/path/to/recording --output /absolute/path/to/new_alignment_folder
python3 -m unittest discover -s tools -p 'test_align_session.py'
```

The output folder must be new or empty and outside the original recording. Input hashes are recorded. Original files are never rewritten.

- Host anchors: piecewise interpolation, bounded extrapolation at outer boundaries, no bridging detected clock jumps. Detection thresholds are documented in the generated report; they cannot rule out smaller undetected jumps.
- Polar: a shared model per source/host segment preserves ECG/ACC relative source time. It is a relative lower-envelope estimate with unknown transport delay, not an absolute sample-time calibration. Short or insufficient recordings remain unmapped.
- OpenEarable: measure-only T1–T4 results map source time through phone Unix anchors. Pre-write offsets are not added twice.
- ElasTech/HR: receipt-only estimates; no fabricated evenly spaced hardware timestamps or absolute RR beat time.
- Audio: compact valid frame intervals/formulas by default. Invalidated segments are rejected, including earlier anchors. Full frame CSV requires `--audio-frames` and may be very large. No WAV filename/start-time fallback.

Optional `--markers /path/to/reference.csv` has columns:

```text
stream,segment,source_time_us,reference_elapsed_us,event_id,role
```

Use distinct physical events for `train` and `validate`; at least two distinct training times for an affine model. With only two training events a perfect fit is algebraic, not validation. Report the held-out residuals **and** uncertainty in identifying the common physical event. ElasTech marker calibration acts on receipt time and remains empirical. The tool never automatically marks hardware validation true.

The old P001-V01-R01 recording was processed into [alignment_v4](../../../analysis/outputs/device_sync_20261113/polar_elastech_P001-V01-R01/alignment_v4/alignment.md). It contains no ear/audio timing information and cannot validate the new three-device path.

## Next S24 Ultra test

1. Install research.15 over OpenWearables H10. Connect the ears in Android Bluetooth for LE Audio and in the app for BLE sensors; connect the ElasTech receiver and H10. Check live signals and the selected audio input.
2. Start a short stationary recording. Wait until requested inputs have delivered data; inspect any waiting/stale message. Record for 3–5 minutes and export the whole session archive.
3. Check actual audio route, frame anchors and invalidation flags; per-ear measurements/segments; Polar actual settings and first-batch waits; belt receipt batches and final file state. This is an acquisition/metadata test, not an accuracy certification.
4. Before experimental use, specify a timing tolerance for each signal pair and design a physical reference observable in those channels. Include reference events near the start and end and held-out events throughout; quantify event-detection and mechanical/acoustic propagation uncertainty. If existing sensors cannot observe a sufficiently precise common reference, add a suitable reference measurement rather than claiming an unmeasured bound.
5. Test long recording, screen lock, disconnect/reconnect and audio-route change. Split or reject invalid segments. Preserve calibration provenance with each recording.

## Validation

SDK timing regression suite, native PCM timeline tests, Flutter capture/participant/UI regressions, and standard-library alignment tests are run for this release. Counts and final APK hash are recorded in `analysis/reports/sync_audit_20261113/综合复核与修复_20261113.md`. No S24 Ultra hardware validation was performed during this change; the user requested an APK for self-installation.
