---
name: openwearables-session-pipeline
description: Collect OpenEarable 2.x SD recordings into an exported OpenWearables Android session, verify the copied originals, derive auditable software session-time coordinates for OpenEarable, ElasTech, and Polar H10, decode every earbud part, and save reusable arrays, quality reports, and analysis figures. Use when the user asks to collect, merge, parse, inspect, plot, or quality-check a multi-device OpenWearables session from the S24 Ultra plus one or two OpenEarable SD cards.
---

# OpenWearables Session Pipeline

Run the bundled pipeline instead of manually moving or concatenating files. It is intentionally non-destructive and keeps collection, clock mapping, parsing, and plotting as separate auditable stages.

## Inputs

Require the exact exported phone session directory containing `session.json` and `research_observations.csv`. Accept any number of SD roots with repeated `--sd`; volume names and argument order do not establish left/right identity.

If the SD files were already collected and verified in `collected_sd_manifest.json`, omit `--sd`. Never guess which phone session belongs to an SD file from timestamps alone.

## Run

From the `open_wearable` repository root, use the project analysis environment:

```bash
conda run -n COPD python \
  .agents/skills/openwearables-session-pipeline/scripts/run_pipeline.py \
  /absolute/path/to/OpenWearables_Recording_... \
  --sd /Volumes/Left \
  --sd /Volumes/Right \
  --output-dir /absolute/path/to/new_analysis_directory
```

Use a new or empty output directory outside the source session. The pipeline refuses to overwrite existing analysis results.

## Required behavior

1. Associate `.oe` files only through the unique prefixes saved in `session.json`.
2. Verify every collected copy with SHA-256 and recheck all source-session hashes after analysis.
3. Keep every matching `.oe` split as an independent part. Never byte-concatenate or silently select only the longest ear.
4. Decode both ears and preserve original values and integer timestamps.
5. Add derived session-time arrays and explicit valid/extrapolated masks. Never replace the originals.
6. Treat ElasTech and direct H10 heart rate timestamps as phone receipt time. Treat H10 ECG/ACC time as an unvalidated Polar source-to-receipt model.
7. Map earbud SD timestamps only with post-write `measure_only` probes and phone clock anchors. Do not apply `offset_write` twice.
8. Label the result as software clock mapping: `hardware_shared_clock=false`, `hardware_validated=false`, and `cross_device_accuracy_us=null` unless an independent physical reference validates it.
9. Do not filter, normalize, resample, or interpolate signal values. Plot decimation may retain extrema for display only.
10. Produce the output contract in [references/output_contract.md](references/output_contract.md).

## Verify before reporting completion

Read these outputs rather than relying on the command exit code alone:

- `source_validation.json`: all source hashes unchanged, expected ear prefixes present, file header side checked, and parser tail status reported.
- `analysis_summary.json`: both-ear part counts, stream coverage, effective rates, time-map coverage, warnings, and synchronization limits.
- `plots/multidevice_overview.png`: ElasTech, H10 HR/ECG/ACC, and both ears' Inner/Outer microphones, PPG, IMU, and Bone ACC.
- `ANALYSIS_NOTES.md`: plain-language interpretation and limitations.

State missing streams, truncated tails, unconfirmed earbud stop status, invalid clock regions, or unequal left/right duration explicitly. Successful prefix collection proves file association and byte integrity, not SD recording completeness or physical synchronization.

## Optional controls

- `--max-points`: change the display-only point budget per trace.
- `--dpi`: change PNG resolution.
- `--skip-ear-detail`: skip the slower official-parser per-part detail folders; the reusable NPZ files and overview are still produced.
- `--markers`: forward a physical-reference marker CSV to the phone/Polar alignment stage. Do not call the result physically validated without held-out reference evidence.
