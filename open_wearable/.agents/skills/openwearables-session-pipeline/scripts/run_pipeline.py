#!/usr/bin/env python3
"""Collect, decode, align, summarize, and plot one OpenWearables session."""
from __future__ import annotations

import argparse
import csv
import hashlib
import importlib.util
import json
import math
import os
import subprocess
import sys
import tempfile
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

os.environ.setdefault(
    "MPLCONFIGDIR", str(Path(tempfile.gettempdir()) / "openwearables-matplotlib-cache")
)

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

from oe_decoder import decode_oe_file, save_npz
from session_clock import SessionClock, plain


SCRIPT_PATH = Path(__file__).resolve()
REPO_ROOT = SCRIPT_PATH.parents[4]
ASTHMA_ROOT = REPO_ROOT.parents[1]
ANALYZER = ASTHMA_ROOT / "analysis" / "run_analyze.py"
SOURCE_SUFFIXES = {".json", ".csv", ".oe", ".wav"}


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


COLLECTOR = _load_module("ow_collect_sd", REPO_ROOT / "tools" / "collect_sd_recordings.py")
ALIGNER = _load_module("ow_align_session", REPO_ROOT / "tools" / "align_session.py")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def snapshot(root: Path) -> dict[str, dict]:
    result = {}
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.name == ".DS_Store" or path.suffix.lower() not in SOURCE_SUFFIXES:
            continue
        relative = path.relative_to(root).as_posix()
        result[relative] = {"bytes": path.stat().st_size, "sha256": sha256(path)}
    return result


def ensure_unchanged(before: dict, after: dict, *, ignore=()):
    ignored = set(ignore)
    changes = []
    for key, value in before.items():
        if key in ignored:
            continue
        if after.get(key) != value:
            changes.append(key)
    if changes:
        raise ValueError("Input files changed unexpectedly: " + ", ".join(changes))
    return changes


def write_json(path: Path, value):
    path.write_text(json.dumps(plain(value), indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def read_json(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


def validate_manifest(session_dir: Path, session: dict) -> dict:
    path = session_dir / "collected_sd_manifest.json"
    if not path.exists():
        raise ValueError("No collected_sd_manifest.json; provide at least one --sd directory")
    report = read_json(path)
    if report.get("tool") != "collect_sd_recordings":
        raise ValueError("Unexpected SD collection manifest tool")
    if report.get("session_id") != session.get("session_id"):
        raise ValueError("SD collection manifest belongs to another session")
    if report.get("missing_recordings"):
        raise ValueError("Expected OpenEarable recording prefixes are still missing")
    expected = {
        (entry.get("filename_prefix"), entry.get("side"), entry.get("device_id"))
        for entry in session.get("configuration", {}).get("external_recordings", [])
        if entry.get("storage") == "earbud_sd"
    }
    present = set()
    for record in report.get("files", []):
        relative = Path(record["relative_path"])
        if relative.is_absolute() or ".." in relative.parts:
            raise ValueError("Unsafe path in SD collection manifest")
        file_path = session_dir / relative
        if not file_path.is_file() or file_path.is_symlink():
            raise ValueError(f"Missing collected OpenEarable file: {relative}")
        actual_sha = sha256(file_path)
        actual_size = file_path.stat().st_size
        if actual_sha != record.get("sha256") or actual_size != record.get("size_bytes"):
            raise ValueError(f"Collected OpenEarable file differs from manifest: {relative}")
        identity = (record.get("filename_prefix"), record.get("side"), record.get("device_id"))
        if identity not in expected:
            raise ValueError(f"Unexpected recording association in manifest: {relative}")
        present.add(identity)
    missing = sorted(expected - present)
    if missing:
        raise ValueError(f"No collected file for expected recording entries: {missing}")
    return report


def _rows(path: Path):
    if not path.exists():
        return []
    with path.open(newline="", encoding="utf-8") as stream:
        return list(csv.DictReader(stream))


def _int(row, key, default=0):
    value = row.get(key)
    return default if value in (None, "") else int(float(value))


def _float(row, key, default=np.nan):
    value = row.get(key)
    return default if value in (None, "") else float(value)


def _effective_rate(t: np.ndarray):
    t = np.asarray(t, dtype=float)
    t = np.unique(t[np.isfinite(t)])
    if len(t) < 2:
        return None
    differences = np.diff(t)
    differences = differences[differences > 0]
    return None if not len(differences) else float(1 / np.median(differences))


def _continuity(t: np.ndarray):
    t = np.asarray(t, dtype=float)
    t = t[np.isfinite(t)]
    if len(t) < 2:
        return {"positive_intervals": 0, "duplicate_or_reverse": 0, "median_dt_s": None, "p95_dt_s": None, "max_dt_s": None}
    delta = np.diff(t)
    positive = delta[delta > 0]
    return {
        "positive_intervals": int(len(positive)),
        "duplicate_or_reverse": int(np.sum(delta <= 0)),
        "median_dt_s": float(np.median(positive)) if len(positive) else None,
        "p95_dt_s": float(np.quantile(positive, 0.95)) if len(positive) else None,
        "max_dt_s": float(np.max(positive)) if len(positive) else None,
    }


def build_phone_arrays(alignment_dir: Path, output_path: Path, duration_s: float):
    arrays = {}
    streams = []

    belt = _rows(alignment_dir / "elastech_aligned.csv")
    belt_t = np.asarray([_float(row, "derived_elapsed_us") / 1e6 for row in belt], dtype=float)
    belt_y = np.asarray([_int(row, "stretch_raw") for row in belt], dtype=np.int32)
    arrays.update(
        elastech_t_s=belt_t,
        elastech_stretch_raw=belt_y,
        elastech_receipt_elapsed_us=np.asarray([_int(row, "elapsed_us") for row in belt], dtype=np.int64),
        elastech_host_utc_us=np.asarray([_int(row, "host_utc_us") for row in belt], dtype=np.int64),
        elastech_rate_field_raw=np.asarray([_int(row, "rate_field_raw") for row in belt], dtype=np.int32),
        elastech_time_mapped=np.isfinite(belt_t),
        elastech_within_session=np.isfinite(belt_t) & (belt_t >= 0) & (belt_t <= duration_s),
    )
    streams.append(_phone_stream("elastech.capacitance", "ElasTech", belt_t, belt_y, "raw capacitance", "phone BLE notification receipt time"))

    hr = _rows(alignment_dir / "polar_hr_aligned.csv")
    hr_t = np.asarray([_float(row, "derived_elapsed_us") / 1e6 for row in hr], dtype=float)
    hr_y = np.asarray([_float(row, "heart_rate_bpm") for row in hr], dtype=float)
    contact = []
    rr_text = []
    for row in hr:
        rr_text.append(row.get("rr_intervals_ms") or "")
        try:
            payload = json.loads(row.get("values_json") or "{}")
            samples = payload.get("samples") or []
            contact.append(bool(samples and samples[0].get("contact")))
        except json.JSONDecodeError:
            contact.append(False)
    arrays.update(
        polar_hr_t_s=hr_t,
        polar_hr_bpm=hr_y,
        polar_hr_receipt_elapsed_us=np.asarray([_int(row, "elapsed_us") for row in hr], dtype=np.int64),
        polar_hr_rr_intervals_ms=np.asarray(rr_text),
        polar_hr_contact=np.asarray(contact, dtype=bool),
        polar_hr_time_mapped=np.isfinite(hr_t),
        polar_hr_within_session=np.isfinite(hr_t) & (hr_t >= 0) & (hr_t <= duration_s),
    )
    streams.append(_phone_stream("polar.hr", "Polar H10 HR", hr_t, hr_y, "bpm", "phone notification receipt time"))

    for kind, value_names, units in (
        ("ecg", ["ecg_uv"], ["uV"]),
        ("acc", ["x_mg", "y_mg", "z_mg"], ["mg", "mg", "mg"]),
    ):
        rows = _rows(alignment_dir / f"polar_{kind}_aligned.csv")
        t = np.asarray([_float(row, "derived_elapsed_us") / 1e6 for row in rows], dtype=float)
        values = np.column_stack(
            [np.asarray([_float(row, name) for row in rows], dtype=float) for name in value_names]
        ) if rows else np.empty((0, len(value_names)), dtype=float)
        prefix = f"polar_{kind}"
        arrays[f"{prefix}_t_s"] = t
        arrays[f"{prefix}_values"] = values
        arrays[f"{prefix}_device_timestamp_ns"] = np.asarray([_int(row, "device_timestamp_ns") for row in rows], dtype=np.int64)
        arrays[f"{prefix}_receipt_elapsed_us"] = np.asarray([_int(row, "elapsed_us") for row in rows], dtype=np.int64)
        arrays[f"{prefix}_host_monotonic_ns"] = np.asarray([_int(row, "host_monotonic_ns") for row in rows], dtype=np.int64)
        arrays[f"{prefix}_connection_segment"] = np.asarray([_int(row, "connection_segment") for row in rows], dtype=np.int32)
        arrays[f"{prefix}_batch_index"] = np.asarray([_int(row, "batch_index") for row in rows], dtype=np.int64)
        arrays[f"{prefix}_sample_index"] = np.asarray([_int(row, "sample_index") for row in rows], dtype=np.int32)
        arrays[f"{prefix}_time_mapped"] = np.isfinite(t)
        arrays[f"{prefix}_within_session"] = np.isfinite(t) & (t >= 0) & (t <= duration_s)
        stream_id = f"polar.{kind}"
        streams.append(_phone_stream(stream_id, f"Polar H10 {kind.upper()}", t, values, units, "Polar source timestamp through unvalidated source-to-receipt model"))

    metadata = {
        "time_extrapolated_mask_available": False,
        "note": "Original phone and Polar timestamps are preserved. Derived time is produced by tools/align_session.py.",
        "signals_filtered": False,
        "signals_resampled": False,
    }
    arrays["metadata_json"] = np.asarray(json.dumps(metadata, ensure_ascii=False))
    np.savez_compressed(output_path, **arrays)
    return arrays, streams


def _phone_stream(stream_id, label, t, values, unit, time_basis):
    array = np.asarray(values)
    finite = array[np.isfinite(array)] if array.size else np.asarray([])
    valid_t = np.asarray(t, dtype=float)
    valid_t = valid_t[np.isfinite(valid_t)]
    return {
        "id": stream_id,
        "label": label,
        "source": "phone_session",
        "decoded_samples": int(len(t)),
        "channels": 1 if array.ndim < 2 else int(array.shape[1]),
        "units": unit,
        "effective_rate_hz": _effective_rate(t),
        "time_basis": time_basis,
        "mapped_samples": int(len(valid_t)),
        "session_first_s": float(np.min(valid_t)) if len(valid_t) else None,
        "session_last_s": float(np.max(valid_t)) if len(valid_t) else None,
        "minimum": float(np.min(finite)) if len(finite) else None,
        "maximum": float(np.max(finite)) if len(finite) else None,
        "continuity": _continuity(t),
        "hardware_validated": False,
    }


def _minmax_indices(values: np.ndarray, max_points: int):
    values = np.asarray(values)
    count = len(values)
    if count <= max_points:
        return np.arange(count, dtype=np.int64)
    bins = max(1, max_points // 2)
    step = int(math.ceil(count / bins))
    selected = []
    for start in range(0, count, step):
        stop = min(start + step, count)
        block = values[start:stop]
        finite = np.flatnonzero(np.isfinite(block))
        if not len(finite):
            continue
        data = block[finite]
        selected.extend((start + int(finite[np.argmin(data)]), start + int(finite[np.argmax(data)])))
    return np.asarray(sorted(set(selected)), dtype=np.int64)


def _plot_line(ax, t, y, max_points, *, label=None, color=None, linewidth=0.75):
    t = np.asarray(t, dtype=float)
    y = np.asarray(y, dtype=float)
    valid = np.isfinite(t) & np.isfinite(y)
    if not np.any(valid):
        return
    indices0 = np.flatnonzero(valid)
    chosen = _minmax_indices(y[valid], max_points)
    indices = indices0[chosen]
    tt, yy = t[indices], y[indices]
    order = np.argsort(tt, kind="stable")
    tt, yy = tt[order], yy[order]
    # Do not connect extrema across samples with an invalid time mapping.
    if not np.all(valid):
        invalid_count = np.cumsum(~valid)[indices[order]]
        breaks = np.flatnonzero(np.diff(invalid_count) != 0) + 1
        tt, yy = np.insert(tt, breaks, np.nan), np.insert(yy, breaks, np.nan)
    ax.plot(tt, yy, label=label, color=color, linewidth=linewidth, rasterized=True)


def _audio_preview(arrays, channel: int, max_points: int):
    pcm = arrays["audio_pcm_int16"][:, channel]
    indices = _minmax_indices(pcm, max_points)
    if not len(indices):
        return np.asarray([]), np.asarray([])
    offsets = arrays["audio_packet_frame_offset"]
    counts = arrays["audio_packet_frame_count"]
    packet = np.searchsorted(offsets[1:], indices, side="right")
    rate = float(arrays["audio_nominal_sample_rate_hz"])
    end = arrays["audio_packet_t_s"][packet]
    within = indices - offsets[packet]
    t = end + (within - counts[packet]) / rate
    valid = arrays["audio_packet_time_mapped"][packet] & arrays["audio_packet_within_session"][packet]
    return np.where(valid, t, np.nan), pcm[indices]


def _ear_stream(info, arrays, side, part_name, sid, group, components, stream_id, label, unit):
    prefix = f"sensor_{sid:02d}"
    t = arrays.get(f"{prefix}_t_s", np.asarray([]))
    values = []
    for component in components:
        key = f"{prefix}__{group}__{component}"
        if key in arrays:
            values.append(arrays[key])
    matrix = np.column_stack(values) if values else np.empty((len(t), 0))
    valid = arrays.get(f"{prefix}_time_mapped", np.zeros(len(t), dtype=bool))
    extrapolated = arrays.get(f"{prefix}_time_extrapolated", np.zeros(len(t), dtype=bool))
    within = arrays.get(f"{prefix}_within_session", np.zeros(len(t), dtype=bool))
    finite_values = matrix[np.isfinite(matrix)] if matrix.size else np.asarray([])
    valid_time = t[valid & np.isfinite(t)] if len(t) else np.asarray([])
    configured = info.get("sensor_schema", {}).get(str(sid), {}).get("selected_rate_hz")
    return {
        "id": f"{side}.{stream_id}.{part_name}",
        "label": f"{side.title()} {label}",
        "side": side,
        "part": part_name,
        "source_file": info["source_basename"],
        "sensor_id": sid,
        "components": components,
        "unit": unit,
        "decoded_samples": int(len(t)),
        "configured_rate_hz": configured,
        "source_timestamp_rate_hz": _effective_rate(t),
        "mapped_samples": int(np.sum(valid)),
        "extrapolated_samples": int(np.sum(extrapolated)),
        "within_session_samples": int(np.sum(within)),
        "session_first_s": float(np.min(valid_time)) if len(valid_time) else None,
        "session_last_s": float(np.max(valid_time)) if len(valid_time) else None,
        "minimum": float(np.min(finite_values)) if len(finite_values) else None,
        "maximum": float(np.max(finite_values)) if len(finite_values) else None,
        "continuity": _continuity(t[valid] if len(t) else t),
        "time_mapping_is_physical_validation": False,
    }


def build_ear_streams(decoded_parts):
    streams = []
    for part in decoded_parts:
        info, arrays = part["info"], part["arrays"]
        side, part_name = part["side"], part["part_name"]
        rate = float(arrays["audio_nominal_sample_rate_hz"])
        packet_valid = arrays["audio_packet_time_mapped"]
        packet_within = arrays["audio_packet_within_session"]
        packet_t = arrays["audio_packet_t_s"]
        valid_t = packet_t[packet_valid & np.isfinite(packet_t)]
        pcm = arrays["audio_pcm_int16"]
        for channel, name in enumerate(("inner", "outer")):
            values = pcm[:, channel] if len(pcm) else np.asarray([])
            streams.append(
                {
                    "id": f"{side}.audio_{name}.{part_name}",
                    "label": f"{side.title()} {name.title()} microphone",
                    "side": side,
                    "part": part_name,
                    "source_file": info["source_basename"],
                    "sensor_id": 2,
                    "decoded_samples": int(len(values)),
                    "configured_rate_hz": rate if np.isfinite(rate) else None,
                    "mapped_packets": int(np.sum(packet_valid)),
                    "within_session_packets": int(np.sum(packet_within)),
                    "extrapolated_packets": int(np.sum(arrays["audio_packet_time_extrapolated"])),
                    "session_first_packet_end_s": float(np.min(valid_t)) if len(valid_t) else None,
                    "session_last_packet_end_s": float(np.max(valid_t)) if len(valid_t) else None,
                    "minimum": int(np.min(values)) if len(values) else None,
                    "maximum": int(np.max(values)) if len(values) else None,
                    "digital_min_count": int(np.sum(values == -32768)) if len(values) else 0,
                    "digital_max_count": int(np.sum(values == 32767)) if len(values) else 0,
                    "time_basis": "packet end mapped by software; frame positions inferred backward at nominal rate",
                    "hardware_validated": False,
                }
            )
        definitions = [
            (4, "photoplethysmography", ["red", "ir", "green", "ambient"], "ppg", "PPG", "ADC"),
            (0, "accelerometer", ["x", "y", "z"], "imu_acc", "IMU accelerometer", "m/s^2"),
            (0, "gyroscope", ["x", "y", "z"], "imu_gyro", "IMU gyroscope", "dps"),
            (0, "magnetometer", ["x", "y", "z"], "imu_mag", "IMU magnetometer", "uT"),
            (7, "accelerometer", ["x", "y", "z"], "bone_acc", "Bone ACC", "LSB"),
            (1, "temperature_sensor", ["temperature"], "ear_temperature", "Ear temperature", "degC"),
            (1, "barometer", ["pressure"], "ear_pressure", "Ear pressure", "Pa"),
            (6, "optical_temperature_sensor", ["temperature"], "skin_temperature", "Skin temperature", "degC"),
        ]
        for definition in definitions:
            streams.append(_ear_stream(info, arrays, side, part_name, *definition))
    return streams


def create_overview(output: Path, session: dict, phone, decoded_parts, streams, max_points: int, dpi: int):
    colors = ["#2A9D8F", "#E76F51", "#457B9D", "#E9C46A"]
    figure, axes = plt.subplots(5, 3, figsize=(16, 9), sharex=True, constrained_layout=False)
    figure.subplots_adjust(left=0.075, right=0.985, top=0.865, bottom=0.08, hspace=0.55, wspace=0.20)
    session_id = session.get("session_id", "Unknown session")
    duration = float(session.get("elapsed_us", 0)) / 1e6
    figure.suptitle("OpenWearables multi-device raw-data overview", fontsize=15, fontweight="bold", y=0.988)
    figure.text(0.5, 0.957, f"{session_id} · {duration:.1f} s", ha="center", fontsize=9.5)
    figure.text(0.5, 0.933, "Raw values · software time mapping · physical synchronization not validated", ha="center", fontsize=8.5, color="#8A3B3B")
    for x, title in zip((0.205, 0.53, 0.855), ("Phone references", "Left OpenEarable SD", "Right OpenEarable SD")):
        figure.text(x, 0.895, title, ha="center", fontsize=11, fontweight="bold")

    phone_specs = [
        ("elastech_t_s", "elastech_stretch_raw", "ElasTech", "raw"),
        ("polar_hr_t_s", "polar_hr_bpm", "H10 heart rate", "bpm"),
        ("polar_ecg_t_s", "polar_ecg_values", "H10 ECG", "µV"),
        ("polar_acc_t_s", "polar_acc_values", "H10 ACC", "mg"),
    ]
    for row, (time_key, value_key, label, unit) in enumerate(phone_specs):
        ax = axes[row, 0]
        t = phone.get(time_key, np.asarray([]))
        value = phone.get(value_key, np.asarray([]))
        if value.ndim == 1 or (value.ndim == 2 and value.shape[1] == 1):
            value = value if value.ndim == 1 else value[:, 0]
            _plot_line(ax, t, value, max_points, color=colors[0])
        else:
            for channel in range(value.shape[1]):
                _plot_line(ax, t, value[:, channel], max_points, label="XYZ"[channel] if channel < 3 else str(channel), color=colors[channel])
            ax.legend(loc="upper right", fontsize=6, frameon=False, ncol=value.shape[1])
        rate = _effective_rate(t)
        ax.set_title(f"{label} · {rate:.1f} Hz observed" if rate else label, loc="left", fontsize=8)
        ax.set_ylabel(unit, fontsize=7)

    coverage_ax = axes[4, 0]
    coverage_items = []
    for prefix, label in (("elastech.", "ElasTech"), ("polar.hr", "H10 HR"), ("polar.ecg", "H10 ECG"), ("polar.acc", "H10 ACC"), ("left.", "Left ear"), ("right.", "Right ear")):
        endpoints = []
        for stream in streams:
            if not stream["id"].startswith(prefix):
                continue
            first = stream.get("session_first_s", stream.get("session_first_packet_end_s"))
            last = stream.get("session_last_s", stream.get("session_last_packet_end_s"))
            if first is not None and last is not None and last >= first:
                endpoints.append((float(first), float(last)))
        if endpoints:
            coverage_items.append((label, min(item[0] for item in endpoints), max(item[1] for item in endpoints)))
    for index, (label, first, last) in enumerate(coverage_items):
        coverage_ax.barh(index, last - first, left=first, height=0.6, color=colors[index % len(colors)], alpha=0.8)
    coverage_ax.set_yticks(range(len(coverage_items)), [item[0] for item in coverage_items], fontsize=5.5)
    coverage_ax.set_title("Mapped endpoint coverage (selected streams)", loc="left", fontsize=8)

    for column, side in ((1, "left"), (2, "right")):
        side_parts = [part for part in decoded_parts if part["side"] == side]
        row_titles = ["Inner microphone", "Outer microphone", "PPG", "IMU accelerometer", "Bone ACC"]
        units = ["PCM", "PCM", "ADC", "m/s²", "LSB"]
        for row, title in enumerate(row_titles):
            axes[row, column].set_ylabel(units[row], fontsize=7)
        for part_index, part in enumerate(side_parts):
            arrays = part["arrays"]
            color = colors[part_index % len(colors)]
            for channel in (0, 1):
                t, value = _audio_preview(arrays, channel, max_points)
                _plot_line(axes[channel, column], t, value, max_points, color=color)
            definitions = [
                (2, 4, "photoplethysmography", ["red", "ir", "green", "ambient"]),
                (3, 0, "accelerometer", ["x", "y", "z"]),
                (4, 7, "accelerometer", ["x", "y", "z"]),
            ]
            for row, sid, group, components in definitions:
                prefix = f"sensor_{sid:02d}"
                t = arrays.get(f"{prefix}_t_s", np.asarray([]))
                valid = arrays.get(f"{prefix}_time_mapped", np.zeros(len(t), dtype=bool)) & arrays.get(f"{prefix}_within_session", np.zeros(len(t), dtype=bool))
                for component_index, component in enumerate(components):
                    key = f"{prefix}__{group}__{component}"
                    if key in arrays:
                        _plot_line(
                            axes[row, column],
                            np.where(valid, t, np.nan),
                            arrays[key],
                            max_points,
                            label=component.upper(),
                            color=colors[component_index % len(colors)],
                        )
        if side_parts:
            first = side_parts[0]["info"]
            rate_map = {sid: first.get("sensor_schema", {}).get(str(sid), {}).get("selected_rate_hz") for sid in (2, 4, 0, 7)}
            rate_labels = [rate_map[2], rate_map[2], rate_map[4], rate_map[0], rate_map[7]]
            for row, rate in enumerate(rate_labels):
                suffix = f" · {rate/1000:g} kHz configured" if rate and rate >= 1000 else f" · {rate:g} Hz configured" if rate else ""
                axes[row, column].set_title(row_titles[row] + suffix, loc="left", fontsize=8)
        else:
            for row, title in enumerate(row_titles):
                axes[row, column].set_title(title, loc="left", fontsize=8)
            axes[2, column].text(0.5, 0.5, f"No {side} recording", transform=axes[2, column].transAxes, ha="center", color="#A33")
        for row in (2, 3, 4):
            if axes[row, column].lines:
                axes[row, column].legend(loc="upper right", fontsize=5, frameon=False, ncol=2)

    for ax in axes.ravel():
        ax.grid(True, color="#E4E4E4", linewidth=0.5)
        ax.tick_params(labelsize=6)
        ax.set_xlim(0, max(duration, 1))
        for spine in ("top", "right"):
            ax.spines[spine].set_visible(False)
    for column in range(3):
        axes[4, column].set_xlabel("Session time (s)", fontsize=8)
    output.parent.mkdir(parents=True, exist_ok=True)
    figure.savefig(output, dpi=dpi, facecolor="white")
    plt.close(figure)


def run_official_detail(source_file: Path, output_root: Path, max_points: int, dpi: int):
    command = [
        sys.executable,
        str(ANALYZER),
        str(source_file),
        "--output-dir",
        str(output_root),
        "--plot",
        "time",
        "--export-data",
        "npz",
        "--no-legacy-products",
        "--max-time-points",
        str(max_points),
        "--dpi",
        str(dpi),
    ]
    result = subprocess.run(command, cwd=ASTHMA_ROOT, text=True, capture_output=True)
    (output_root / "pipeline_stdout.log").write_text(result.stdout, encoding="utf-8")
    (output_root / "pipeline_stderr.log").write_text(result.stderr, encoding="utf-8")
    if result.returncode:
        raise RuntimeError(f"Official per-ear analyzer failed for {source_file.name}; see {output_root}")


def build_notes(session, collection, decoded_parts, streams, warnings, output_dir):
    side_counts = defaultdict(int)
    for part in decoded_parts:
        side_counts[part["side"]] += 1
    lines = [
        "# OpenWearables 多设备会话分析说明",
        "",
        f"- 会话：`{session.get('session_id')}`",
        f"- 手机会话时长：{float(session.get('elapsed_us', 0))/1e6:.3f} s",
        f"- 已归集 OpenEarable 文件：左耳 {side_counts['left']} 个分卷，右耳 {side_counts['right']} 个分卷",
        f"- ElasTech / Polar / 双耳解析结果：见 `{output_dir.name}/analysis_summary.json`",
        "",
        "## 已验证事实",
        "",
        "- SD 文件通过会话内唯一文件名前缀关联，并逐文件核对 SHA-256。",
        "- 每个 `.oe` 分卷独立解析，没有二进制拼接、补点、重采样、滤波或归一化。",
        "- 原始传感器值和整数时间戳保存在 `parsed/`；绘图只做显示用抽稀。",
        "- 文件头左右耳身份已与会话记录核对；文件头设备 ID 被保留，但尚未证明等同于 BLE MAC。",
        "",
        "## 时间含义",
        "",
        "- ElasTech 与 H10 直接心率使用手机收到通知时的会话时间。",
        "- H10 ECG/ACC 使用 Polar 源时间戳到手机接收时钟的软件模型，仍包含未知最小传输延迟。",
        "- OpenEarable SD 使用录制后的 `measure_only` T1–T4 探测与手机时钟锚点映射；音频逐帧位置从块末时间按名义采样率反推。",
        "- 因此三类设备现在可画在同一软件会话坐标上，但这不是共同硬件采样时钟，也没有得到微秒级物理同步精度。",
        "",
        "## 质量与限制",
        "",
    ]
    lines.extend([f"- {warning}" for warning in warnings] or ["- 未发现新增流水线告警；仍保留下述固有限制。"])
    lines += [
        "- `all_expected_prefixes_collected` 只证明每个预期前缀至少找到一个文件；无法发现从未提供的后续分卷。",
        "- 哈希一致证明复制字节一致，不证明 SD 已正常停止、写入完整或采样同步。",
        "- `time_mapped=true` 只表示软件映射条件满足，不代表该样本具有物理同步或生理有效性。",
        "",
        "## 建议查看顺序",
        "",
        "1. `plots/multidevice_overview.png`：先看各设备是否持续有波形与共同覆盖。",
        "2. `analysis_summary.json`：检查每路样本数、速率、映射/外推数量和告警。",
        "3. `source_validation.json`：核对文件、哈希、解析尾部和左右耳。",
        "4. `ear_detail/`：查看官方解析器生成的每耳每分卷细图与导出。",
        "",
        f"归集状态：`{collection.get('status')}`。硬件共享时钟：`false`；跨设备精度：`null`。",
    ]
    return "\n".join(lines) + "\n"


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session_dir", type=Path)
    parser.add_argument("--sd", action="append", type=Path, default=[], help="SD root; repeat for both cards")
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--markers", type=Path)
    parser.add_argument("--max-points", type=int, default=4000)
    parser.add_argument("--dpi", type=int, default=160)
    parser.add_argument("--skip-ear-detail", action="store_true")
    return parser.parse_args()


def main():
    args = parse_args()
    if args.max_points < 200 or args.dpi < 72:
        raise SystemExit("--max-points must be >=200 and --dpi must be >=72")
    session_dir = args.session_dir.resolve()
    output_dir = args.output_dir.resolve()
    if not session_dir.is_dir() or not (session_dir / "session.json").is_file() or not (session_dir / "research_observations.csv").is_file():
        raise SystemExit("Session directory must contain session.json and research_observations.csv")
    if output_dir == session_dir or session_dir in output_dir.parents:
        raise SystemExit("Output directory must be outside the source session")
    if output_dir.exists() and any(output_dir.iterdir()):
        raise SystemExit("Output directory must be new or empty")
    output_dir.mkdir(parents=True, exist_ok=True)
    session = read_json(session_dir / "session.json")
    pre_collection = snapshot(session_dir)

    if args.sd:
        collection = COLLECTOR.collect(session_dir, [path.resolve() for path in args.sd])
        if collection.get("missing_recordings"):
            raise SystemExit("SD collection is incomplete: " + json.dumps(collection["missing_recordings"], ensure_ascii=False))
    collection = validate_manifest(session_dir, session)
    after_collection = snapshot(session_dir)
    ensure_unchanged(pre_collection, after_collection, ignore={"collected_sd_manifest.json"})
    analysis_baseline = snapshot(session_dir)

    alignment_dir = output_dir / "alignment"
    alignment = ALIGNER.align_session(session_dir, alignment_dir, args.markers, False)
    if alignment.get("hardware_validated") is not False or alignment.get("cross_device_accuracy_us") is not None:
        raise ValueError("Alignment audit unexpectedly claims physical validation")
    clock = SessionClock(session_dir)
    write_json(alignment_dir / "ear_clock_mapping.json", clock.report())

    parsed_dir = output_dir / "parsed"
    parsed_dir.mkdir()
    duration_s = float(session.get("elapsed_us", 0)) / 1e6
    phone, phone_streams = build_phone_arrays(alignment_dir, parsed_dir / "phone_arrays.npz", duration_s)

    decoded_parts = []
    decoder_records = []
    counts = defaultdict(int)
    for record in collection.get("files", []):
        side = record.get("side")
        if side not in ("left", "right"):
            continue
        counts[side] += 1
        part_name = f"part{counts[side]:02d}"
        source_file = session_dir / record["relative_path"]
        info, arrays = decode_oe_file(
            source_file,
            expected_sha256=record["sha256"],
            expected_side=side,
            clock=clock,
            allow_partial=True,
        )
        npz_path = parsed_dir / f"{side}_{part_name}.npz"
        save_npz(npz_path, arrays)
        decoded_parts.append(
            {"side": side, "part_name": part_name, "record": record, "source": source_file, "info": info, "arrays": arrays, "npz": npz_path}
        )
        decoder_records.append(info)
        if not args.skip_ear_detail:
            detail_root = output_dir / "ear_detail" / f"{side}_{part_name}"
            detail_root.mkdir(parents=True)
            run_official_detail(source_file, detail_root, args.max_points, args.dpi)

    ear_streams = build_ear_streams(decoded_parts)
    streams = phone_streams + ear_streams
    warnings = [
        "Physical synchronization has not been validated; the common axis is a software mapping.",
        "OpenEarable split completeness is unknown when a later SD split was never supplied.",
    ]
    external = session.get("configuration", {}).get("external_recordings", [])
    for entry in external:
        if entry.get("storage") == "earbud_sd" and entry.get("status") not in ("stopped_configuration_confirmed", "stopped"):
            warnings.append(f"{entry.get('side') or entry.get('device_id')} OpenEarable stop status: {entry.get('status')}")
    for part in decoded_parts:
        info = part["info"]
        if info["parser_stop_reason"] != "complete_file":
            warnings.append(f"{info['source_basename']} decoded only through a valid prefix: {info['parser_stop_reason']}")
        if info["time_mapping_errors"]:
            warnings.append(f"{info['source_basename']} has unmapped stream time: {info['time_mapping_errors']}")

    plot_path = output_dir / "plots" / "multidevice_overview.png"
    create_overview(plot_path, session, phone, decoded_parts, streams, args.max_points, args.dpi)

    final_snapshot = snapshot(session_dir)
    ensure_unchanged(analysis_baseline, final_snapshot)
    validation_files = []
    manifest_by_path = {record["relative_path"]: record for record in collection.get("files", [])}
    for relative, values in final_snapshot.items():
        expected = manifest_by_path.get(relative)
        validation_files.append(
            {
                "relative_path": relative,
                "bytes": values["bytes"],
                "sha256_before_analysis": analysis_baseline[relative]["sha256"],
                "sha256_after_analysis": values["sha256"],
                "unchanged_during_analysis": analysis_baseline[relative] == values,
                "collection_manifest_sha256_match": None if expected is None else expected["sha256"] == values["sha256"],
            }
        )
    source_validation = {
        "schema_version": 1,
        "session_id": session.get("session_id"),
        "generated_at_utc": datetime.now(timezone.utc).isoformat(),
        "status": "pass_with_warnings" if warnings else "pass",
        "files": validation_files,
        "association_basis": "session filename prefix only",
        "device_identity_verified": False,
        "sampling_alignment_validated": False,
        "split_completeness": "unknown_for_unavailable_parts",
        "openearable_parsing": decoder_records,
        "all_source_files_unchanged_during_analysis": analysis_baseline == final_snapshot,
        "collection_note": "When --sd is used, verified earable_sd files and collected_sd_manifest.json are intentionally added to the session; pre-existing source data are not overwritten.",
    }
    write_json(output_dir / "source_validation.json", source_validation)

    summary = {
        "schema_version": 1,
        "session_id": session.get("session_id"),
        "generated_at_utc": datetime.now(timezone.utc).isoformat(),
        "session_duration_s": duration_s,
        "collection": {
            "status": collection.get("status"),
            "expected_recordings": collection.get("expected_recordings"),
            "file_count": len(collection.get("files", [])),
            "split_completeness": "unknown_for_unavailable_parts",
        },
        "processing": {
            "values_filtered": False,
            "values_normalized": False,
            "signals_resampled": False,
            "plot_decimation": "per-bin extrema retention; display only",
            "max_plot_points_per_trace": args.max_points,
        },
        "timing": {
            "target_axis": "capture_session_monotonic elapsed seconds",
            "alignment_report": "alignment/alignment.json",
            "ear_clock_report": "alignment/ear_clock_mapping.json",
            "hardware_shared_clock": False,
            "hardware_validated": False,
            "cross_device_accuracy_us": None,
            "meaning": "software coordinate for comparison; not proof of simultaneous hardware sampling",
        },
        "streams": streams,
        "warnings": warnings,
        "artifacts": {
            "overview": "plots/multidevice_overview.png",
            "phone_arrays": "parsed/phone_arrays.npz",
            "ear_arrays": [str(part["npz"].relative_to(output_dir)) for part in decoded_parts],
            "source_validation": "source_validation.json",
            "notes": "ANALYSIS_NOTES.md",
        },
    }
    write_json(output_dir / "analysis_summary.json", summary)
    (output_dir / "ANALYSIS_NOTES.md").write_text(
        build_notes(session, collection, decoded_parts, streams, warnings, output_dir), encoding="utf-8"
    )
    print(
        json.dumps(
            {
                "status": "complete",
                "session_id": session.get("session_id"),
                "output": str(output_dir),
                "ear_parts": dict(counts),
                "overview": str(plot_path),
                "hardware_validated": False,
                "cross_device_accuracy_us": None,
            },
            ensure_ascii=False,
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

