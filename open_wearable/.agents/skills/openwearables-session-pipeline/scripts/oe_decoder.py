#!/usr/bin/env python3
"""Strict per-file OpenEarable decoder with original-value preservation."""
from __future__ import annotations

import hashlib
import io
import json
import os
import re
import struct
from collections import defaultdict
from importlib.metadata import PackageNotFoundError, version
from pathlib import Path

import numpy as np
from open_wearables.parsing.audio import interleaved_mic_to_stereo
from open_wearables.parsing.headers import read_oe_header
from open_wearables.parsing.payload_parsers import MicPayloadParser, SchemePayloadParser


SIDE_CODE = {"left": 0, "right": 1}
KNOWN_UNITS = {
    (0, "ACCELEROMETER"): "m/s^2",
    (0, "GYROSCOPE"): "dps",
    (0, "MAGNETOMETER"): "uT",
    (1, "TEMPERATURE_SENSOR"): "degC",
    (1, "BAROMETER"): "Pa",
    (2, "MICROPHONE"): "PCM counts",
    (4, "PHOTOPLETHYSMOGRAPHY"): "ADC",
    (6, "OPTICAL_TEMPERATURE_SENSOR"): "degC",
    (7, "ACCELEROMETER"): "LSB",
}


def _slug(value: str) -> str:
    value = re.sub(r"[^a-z0-9]+", "_", str(value).lower()).strip("_")
    return value or "value"


def _digest_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _package_version() -> str:
    for name in ("open-wearables", "open_wearables"):
        try:
            return version(name)
        except PackageNotFoundError:
            pass
    return "unknown"


def _selected_rate(header, sid: int):
    options = header.sensor_config_options.get(sid)
    if options is None or options.frequency_options is None:
        return None
    frequency = options.frequency_options
    index = int(frequency.default_frequency_index)
    values = tuple(frequency.frequencies)
    if index < 0 or index >= len(values):
        raise ValueError(f"Invalid default frequency index for sensor {sid}")
    rate = float(values[index])
    if not np.isfinite(rate) or rate <= 0:
        raise ValueError(f"Invalid selected frequency for sensor {sid}")
    return rate


def _schema(header) -> dict:
    result = {}
    for sid, scheme in header.sensor_schemes.items():
        channels = []
        for group in scheme.groups:
            for component in group.components:
                channels.append(
                    {
                        "group": group.name,
                        "component": component.name,
                        "dtype": str(component.data_type).split(".")[-1].lower(),
                        "unit": KNOWN_UNITS.get((int(sid), group.name)),
                    }
                )
        result[str(sid)] = {
            "name": scheme.name,
            "selected_rate_hz": _selected_rate(header, sid),
            "channels": channels,
            "unit_source": "known OpenEarable v3 SID/group mapping; official Python header drops encoded unit text",
        }
    return result


def _map_times(clock, side: str, timestamps: np.ndarray):
    decoded = np.ones(timestamps.shape, dtype=bool)
    try:
        seconds, metadata = clock.map_ear_us(side, timestamps)
        mapped = np.asarray(metadata["valid"], dtype=bool)
        extrapolated = np.asarray(metadata["extrapolated"], dtype=bool)
        within = np.asarray(metadata["within_session"], dtype=bool)
        segment = np.asarray(metadata["host_clock_segment"], dtype=np.int32)
        return seconds, decoded, mapped, extrapolated, within, segment, None
    except (ValueError, KeyError) as error:
        shape = timestamps.shape
        return (
            np.full(shape, np.nan, dtype=np.float64),
            decoded,
            np.zeros(shape, dtype=bool),
            np.zeros(shape, dtype=bool),
            np.zeros(shape, dtype=bool),
            np.zeros(shape, dtype=np.int32),
            str(error),
        )


def decode_oe_file(
    path: Path,
    *,
    expected_sha256: str,
    expected_side: str,
    clock,
    allow_partial: bool = True,
):
    """Decode one `.oe` file; never concatenate or reorder source samples."""
    path = Path(path)
    before = path.stat()
    if not path.is_file() or path.is_symlink():
        raise ValueError(f"OpenEarable input must be a regular non-symlink file: {path}")
    data = path.read_bytes()
    after = path.stat()
    if (before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
        raise ValueError(f"OpenEarable file changed while reading: {path.name}")
    digest = _digest_bytes(data)
    if digest != expected_sha256:
        raise ValueError(f"SHA-256 differs from collection manifest: {path.name}")
    result = read_oe_header(io.BytesIO(data))
    header = result.header
    if header is None:
        raise ValueError(f"No valid OpenEarable header: {path.name}")
    if int(header.version) != 3:
        raise ValueError(f"Only OpenEarable v3 files are supported; got v{header.version}")
    if expected_side not in SIDE_CODE or int(header.side) != SIDE_CODE[expected_side]:
        raise ValueError(
            f"Header side mismatch for {path.name}: expected {expected_side}, code={header.side}"
        )
    if len(header.sensor_ids) != len(set(header.sensor_ids)):
        raise ValueError(f"Duplicate sensor ID in header: {path.name}")

    parsers = {
        int(sid): SchemePayloadParser(scheme)
        for sid, scheme in header.sensor_schemes.items()
        if int(sid) != 2
    }
    sensor_values: dict[int, dict[str, list]] = defaultdict(lambda: defaultdict(list))
    sensor_time: dict[int, dict[str, list]] = defaultdict(lambda: defaultdict(list))
    mic_bytes = bytearray()
    mic_packet_t = []
    mic_counts = []
    mic_packet_indices = []
    packet_table = defaultdict(list)
    sensor_summary = {}
    cursor = int(header.header_size)
    packet_index = 0
    stop_reason = "complete_file"
    error_detail = None

    while cursor < len(data):
        if len(data) - cursor < 10:
            stop_reason = "truncated_packet_header"
            error_detail = {
                "offset": cursor,
                "available_bytes": len(data) - cursor,
                "required_bytes": 10,
            }
            break
        sid, payload_size, timestamp = struct.unpack_from("<BBQ", data, cursor)
        if sid not in header.sensor_ids or payload_size <= 0:
            stop_reason = "invalid_packet_header"
            error_detail = {
                "offset": cursor,
                "sensor_id": sid,
                "payload_size": payload_size,
            }
            break
        payload_end = cursor + 10 + payload_size
        if payload_end > len(data):
            stop_reason = "truncated_packet_payload"
            error_detail = {
                "offset": cursor,
                "sensor_id": sid,
                "declared_payload_bytes": payload_size,
                "available_payload_bytes": len(data) - cursor - 10,
            }
            break
        payload = data[cursor + 10 : payload_end]
        try:
            if sid == 2:
                if payload_size % 4:
                    raise ValueError("stereo int16 microphone payload is not divisible by four")
                sample_count = payload_size // 4
                buffered = True
                period_us = 0
                last_sample_timestamp = timestamp
                mic_bytes.extend(payload)
                mic_packet_t.append(timestamp)
                mic_counts.append(sample_count)
                mic_packet_indices.append(packet_index)
            else:
                parser = parsers[int(sid)]
                samples = parser.parse(payload)
                sample_count = len(samples)
                buffered = bool(parser.is_buffered(payload))
                period_us = (
                    struct.unpack_from("<H", payload, payload_size - 2)[0]
                    if buffered
                    else 0
                )
                last_sample_timestamp = timestamp + max(0, sample_count - 1) * period_us
                scheme = header.sensor_schemes[int(sid)]
                for sample_index, sample in enumerate(samples):
                    sample_t = timestamp + sample_index * period_us
                    sensor_time[int(sid)]["t_us"].append(sample_t)
                    sensor_time[int(sid)]["packet_t_us"].append(timestamp)
                    sensor_time[int(sid)]["packet_index"].append(packet_index)
                    sensor_time[int(sid)]["sample_index"].append(sample_index)
                    sensor_time[int(sid)]["period_us"].append(period_us)
                    for group in scheme.groups:
                        values = sample[group.name]
                        for component in group.components:
                            key = f"{_slug(group.name)}__{_slug(component.name)}"
                            sensor_values[int(sid)][key].append(values[component.name])
        except Exception as error:
            stop_reason = "payload_decode_error"
            error_detail = {
                "offset": cursor,
                "sensor_id": sid,
                "error": str(error),
            }
            break

        packet_table["byte_offset"].append(cursor)
        packet_table["packet_index"].append(packet_index)
        packet_table["sid"].append(sid)
        packet_table["payload_size"].append(payload_size)
        packet_table["timestamp_us"].append(timestamp)
        packet_table["sample_count"].append(sample_count)
        packet_table["buffered"].append(buffered)
        packet_table["period_us"].append(period_us)
        summary = sensor_summary.setdefault(
            str(sid),
            {
                "name": header.sensor_schemes[sid].name,
                "packets": 0,
                "samples": 0,
                "first_packet_us": timestamp,
                "last_packet_us": timestamp,
                "first_sample_us": timestamp,
                "last_sample_us": last_sample_timestamp,
            },
        )
        summary["packets"] += 1
        summary["samples"] += sample_count
        summary["last_packet_us"] = timestamp
        summary["last_sample_us"] = last_sample_timestamp
        cursor = payload_end
        packet_index += 1

    if stop_reason != "complete_file" and not allow_partial:
        raise ValueError(f"Incomplete OpenEarable file {path.name}: {stop_reason}")

    arrays = {
        "packet_byte_offset": np.asarray(packet_table["byte_offset"], dtype=np.int64),
        "packet_index": np.asarray(packet_table["packet_index"], dtype=np.int64),
        "packet_sid": np.asarray(packet_table["sid"], dtype=np.uint8),
        "packet_payload_size": np.asarray(packet_table["payload_size"], dtype=np.uint16),
        "packet_timestamp_us": np.asarray(packet_table["timestamp_us"], dtype=np.int64),
        "packet_sample_count": np.asarray(packet_table["sample_count"], dtype=np.int32),
        "packet_buffered": np.asarray(packet_table["buffered"], dtype=bool),
        "packet_period_us": np.asarray(packet_table["period_us"], dtype=np.int64),
    }
    time_mapping_errors = {}
    for sid in sorted(int(item) for item in header.sensor_ids if int(item) != 2):
        prefix = f"sensor_{sid:02d}"
        times = sensor_time[sid]
        raw_t = np.asarray(times["t_us"], dtype=np.int64)
        arrays[f"{prefix}_raw_t_us"] = raw_t
        arrays[f"{prefix}_packet_t_us"] = np.asarray(times["packet_t_us"], dtype=np.int64)
        arrays[f"{prefix}_source_packet_index"] = np.asarray(times["packet_index"], dtype=np.int64)
        arrays[f"{prefix}_sample_index_in_packet"] = np.asarray(times["sample_index"], dtype=np.uint16)
        arrays[f"{prefix}_packet_period_us"] = np.asarray(times["period_us"], dtype=np.int64)
        for key, values in sensor_values[sid].items():
            arrays[f"{prefix}__{key}"] = np.asarray(values)
        mapped = _map_times(clock, expected_side, raw_t)
        arrays[f"{prefix}_t_s"] = mapped[0]
        arrays[f"{prefix}_decoded_valid"] = mapped[1]
        arrays[f"{prefix}_time_mapped"] = mapped[2]
        arrays[f"{prefix}_time_extrapolated"] = mapped[3]
        arrays[f"{prefix}_within_session"] = mapped[4]
        arrays[f"{prefix}_time_segment_id"] = mapped[5]
        arrays[f"{prefix}_quality_flags"] = np.zeros(raw_t.shape, dtype=np.uint16)
        if mapped[6]:
            time_mapping_errors[prefix] = mapped[6]

    counts = np.asarray(mic_counts, dtype=np.int32)
    packet_t = np.asarray(mic_packet_t, dtype=np.int64)
    offsets = np.r_[np.int64(0), np.cumsum(counts, dtype=np.int64)]
    wire = np.frombuffer(mic_bytes, dtype="<i2")
    if wire.size:
        wire = wire.reshape(-1, 2)
        pcm = wire[:, ::-1].copy()  # saved order: INNER, OUTER
    else:
        wire = np.empty((0, 2), dtype=np.int16)
        pcm = np.empty((0, 2), dtype=np.int16)
    if len(pcm) != int(offsets[-1]):
        raise ValueError("Microphone decoded sample count mismatch")
    mic_check_indices = (
        np.unique(np.linspace(0, len(counts) - 1, min(17, len(counts)), dtype=int))
        if len(counts)
        else np.asarray([], dtype=int)
    )
    for index in mic_check_indices:
        raw = np.asarray(wire[offsets[index] : offsets[index + 1]], dtype="<i2").tobytes()
        official = MicPayloadParser(sample_count=int(counts[index]) * 2).parse(raw)[0]["samples"]
        expected_pcm = interleaved_mic_to_stereo(official)
        if not np.array_equal(pcm[offsets[index] : offsets[index + 1]], expected_pcm):
            raise ValueError("Official microphone raw-value comparison failed")
    mic_rate = _selected_rate(header, 2) if 2 in header.sensor_ids else None
    mic_mapped = _map_times(clock, expected_side, packet_t)
    arrays.update(
        {
            "audio_pcm_int16": pcm,
            "audio_channels": np.asarray(["INNER", "OUTER"]),
            "audio_packet_t_us": packet_t,
            "audio_packet_t_s": mic_mapped[0],
            "audio_packet_frame_offset": offsets,
            "audio_packet_frame_count": counts,
            "audio_source_packet_index": np.asarray(mic_packet_indices, dtype=np.int64),
            "audio_nominal_sample_rate_hz": np.float64(mic_rate or np.nan),
            "audio_packet_decoded_valid": mic_mapped[1],
            "audio_packet_time_mapped": mic_mapped[2],
            "audio_packet_time_extrapolated": mic_mapped[3],
            "audio_packet_within_session": mic_mapped[4],
            "audio_packet_time_segment_id": mic_mapped[5],
            "audio_packet_quality_flags": np.zeros(packet_t.shape, dtype=np.uint16),
        }
    )
    if mic_mapped[6]:
        time_mapping_errors["audio_packet"] = mic_mapped[6]

    info = {
        "source_file": str(path),
        "source_basename": path.name,
        "sha256": digest,
        "source_sha256_matches_manifest": True,
        "size_bytes": len(data),
        "file_version": int(header.version),
        "header_size": int(header.header_size),
        "header_timestamp_us": int(header.timestamp),
        "header_side_code": int(header.side),
        "expected_side": expected_side,
        "header_side_matches_expected": True,
        "header_device_id_hex": f"{int(header.device_id):016X}",
        "hardware_identity_verified": False,
        "identity_note": "Header device ID is retained but not proven equivalent to the session BLE MAC",
        "sensor_schema": _schema(header),
        "bytes_parsed": cursor,
        "bytes_unparsed_at_end": len(data) - cursor,
        "complete_packets": packet_index,
        "parser_stop_reason": stop_reason,
        "trailing_detail": error_detail,
        "partial_decode_allowed": allow_partial,
        "sensors": sensor_summary,
        "audio_frame_count": len(pcm),
        "audio_packet_count": len(packet_t),
        "audio_channels": ["INNER", "OUTER"],
        "audio_nominal_sample_rate_hz": mic_rate,
        "audio_timestamp_semantics": "device microseconds at firmware I2S RX block end/release",
        "audio_frame_time_formula": "packet_end_session_s + (index_in_packet - frame_count) / nominal_rate_hz",
        "official_mic_value_check": {
            "method": "MicPayloadParser plus interleaved_mic_to_stereo exact comparison",
            "checked_packets": int(len(mic_check_indices)),
            "total_packets": int(len(packet_t)),
            "exact_match": True,
        },
        "time_mapping_errors": time_mapping_errors,
        "open_wearables_package_version": _package_version(),
        "signals_filtered": False,
        "signals_resampled": False,
        "values_normalized": False,
    }
    arrays["metadata_json"] = np.asarray(json.dumps(info, ensure_ascii=False))
    return info, arrays


def save_npz(path: Path, arrays: dict):
    path = Path(path)
    if path.exists():
        raise ValueError(f"Refusing to overwrite parsed file: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    np.savez_compressed(path, **arrays)

