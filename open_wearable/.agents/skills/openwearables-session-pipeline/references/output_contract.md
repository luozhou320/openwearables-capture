# Output contract

The output directory is a derived analysis product. Original phone files and SD-card sources remain unchanged. When `--sd` is used, verified copies under `earable_sd/` and `collected_sd_manifest.json` are intentionally added to the exported phone session; existing data files are never overwritten.

| Path | Meaning |
|---|---|
| `alignment/` | Generic phone, ElasTech, and Polar derived-clock CSVs plus the alignment audit. |
| `parsed/phone_arrays.npz` | Original phone/Polar values and timestamps with derived plotting coordinates. |
| `parsed/<side>_partNN.npz` | One lossless decoded OpenEarable part. Original device timestamps coexist with derived session-time arrays and masks. |
| `ear_detail/<side>_partNN/` | Official-parser plots, WAVs, summaries, and NPZ exports for that one `.oe` file. |
| `plots/multidevice_overview.png` | A 16:9 comparison figure covering all requested devices and common streams. |
| `analysis_summary.json` | Machine-readable coverage, sampling, warnings, and time semantics. |
| `source_validation.json` | SHA-256, byte counts, prefix association, header-side checks, parser-tail checks, and post-run immutability audit. |
| `ANALYSIS_NOTES.md` | Human-readable result and limitations. |

## Time semantics

- `elapsed_us` is the phone application's shared monotonic receipt coordinate.
- ElasTech has no recovered hardware sampling clock; repeated frames may share a BLE notification receipt time.
- H10 direct HR/RR is notification receipt time. ECG/ACC retains Polar SDK source timestamps and receives a software source-to-phone model with unknown minimum transport latency.
- OpenEarable sensor timestamps are device microseconds. A T1-T4 probe/phone-anchor model derives session seconds. Audio packet timestamps describe block end/release; individual frame positions are inferred backward from the packet end at the nominal sample rate.
- Repeat observations of the same clock exchange contribute one probe. Exact repeated phone wall-clock ticks contribute one interpolation coordinate. The original observations remain in the CSV. Across reconnects, timestamps with zero or multiple eligible probe models stay unmapped, and no fit spans two connections.
- A valid derived time only means the mapping rules were satisfied. It is not a guarantee of physiological simultaneity or physical sampling accuracy.

## Multi-part rule

Every file matching a saved session prefix is retained as a separate part. The pipeline sorts parts deterministically for display and reports overlaps/gaps where possible, but it does not concatenate binary files or invent continuity. If a split file was never supplied, prefix matching cannot prove that it is missing.

## Failure policy

Fail before analysis when the session is unsafe or ambiguous: missing core files, incomplete expected-prefix collection, manifest/hash mismatch, unsafe paths, header-side mismatch, or a nonempty output directory. Parser tail truncation is preserved as a visible warning and decoded complete packets may still be exported.
