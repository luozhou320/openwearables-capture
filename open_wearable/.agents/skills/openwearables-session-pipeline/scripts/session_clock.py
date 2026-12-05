#!/usr/bin/env python3
"""Auditable OpenEarable device-time to phone-session-time mapping.

This module creates software coordinates only.  It never claims a shared
hardware clock or physical synchronization accuracy.
"""
from __future__ import annotations

import bisect
import csv
import json
from collections import defaultdict
from pathlib import Path

import numpy as np

MAX_EAR_PROBE_DISTANCE_S = 60.0
MAX_HOST_EXTRAPOLATION_NS = 2_000_000_000


def _payload(row: dict) -> dict:
    return json.loads(row.get("values_json") or "{}")


def _ints(values) -> np.ndarray:
    array = np.asarray(values)
    if array.size == 0:
        return array.astype(np.int64)
    if array.dtype.kind not in "iu":
        raise TypeError("Supply original integer timestamps, not epoch floats")
    if array.dtype.kind == "u" and array.max() > np.iinfo(np.int64).max:
        raise OverflowError("Timestamp does not fit signed int64")
    return array.astype(np.int64, copy=False)


def plain(value):
    if isinstance(value, dict):
        return {str(key): plain(item) for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [plain(item) for item in value]
    if isinstance(value, np.ndarray):
        return value.tolist()
    if isinstance(value, np.generic):
        return value.item()
    return value


class HostClock:
    """Piecewise phone clock anchors; never interpolate across clock jumps."""

    def __init__(self, rows: list[dict], jump_us: int = 50_000):
        self.groups: list[list[dict]] = []
        self.jumps: list[dict] = []
        self.invalid = 0
        self.jump_us = jump_us
        previous = None
        for row in rows:
            if row.get("event") != "clock_anchor":
                continue
            data = row.get("_data") or _payload(row)
            try:
                before = int(data["elapsed_us_before"])
                after = int(data["elapsed_us_after"])
                monotonic_ns = int(data["host_monotonic_ns"])
                unix_ns = int(data["host_unix_ns"])
                if after < before:
                    raise ValueError("reversed anchor bounds")
            except (KeyError, TypeError, ValueError):
                self.invalid += 1
                continue
            anchor = {
                "m": monotonic_ns,
                "u": unix_ns,
                "e": (before + after) / 2,
                "before": before,
                "after": after,
                "bound_us": (after - before) / 2
                + int(data.get("host_monotonic_spread_ns", 0)) / 2000,
            }
            reasons = []
            if previous is not None:
                dm = (monotonic_ns - previous["m"]) / 1000
                de = anchor["e"] - previous["e"]
                du = (unix_ns - previous["u"]) / 1000
                threshold = jump_us + anchor["bound_us"] + previous["bound_us"]
                if dm <= 0 or de <= 0:
                    reasons.append("nonmonotonic_anchor")
                if abs(dm - de) > threshold:
                    reasons.append("boottime_vs_session_jump")
                if abs(du - dm) > threshold:
                    reasons.append("wall_clock_jump")
            if previous is None or reasons:
                self.groups.append([])
                if reasons:
                    self.jumps.append(
                        {
                            "after_elapsed_us": previous["e"],
                            "before_elapsed_us": anchor["e"],
                            "reasons": reasons,
                        }
                    )
            anchor["segment"] = len(self.groups)
            self.groups[-1].append(anchor)
            previous = anchor
        if not self.groups:
            raise ValueError("No valid phone clock_anchor rows")
        self.unix_groups = [self._coalesce_unix_ticks(group) for group in self.groups]

    @staticmethod
    def _coalesce_unix_ticks(group):
        # Multiple calls can land on the same millisecond wall-clock tick,
        # even while monotonic and session clocks advance. Retain every raw
        # anchor in the audit; use one representative per Unix coordinate.
        unique = []
        for anchor in group:
            if unique and anchor["u"] == unique[-1]["u"]:
                first = unique[-1]
                first["bound_us"] = max(
                    first["bound_us"], anchor["bound_us"] + abs(anchor["e"] - first["e"])
                )
            else:
                unique.append(anchor.copy())
        return unique

    def map_one(self, value: int, domain: str = "m", hint_elapsed=None):
        candidates = []
        groups = self.unix_groups if domain == "u" else self.groups
        for index, group in enumerate(groups):
            first, last = group[0], group[-1]
            low, high = first[domain], last[domain]
            inside = low <= value <= high
            outer = (
                index == 0
                and low - MAX_HOST_EXTRAPOLATION_NS <= value < low
            ) or (
                index == len(groups) - 1
                and high < value <= high + MAX_HOST_EXTRAPOLATION_NS
            )
            if not inside and not outer:
                continue
            if hint_elapsed is not None and not (
                first["e"] - 2e6 <= hint_elapsed <= last["e"] + 2e6
            ):
                continue
            xs = [item[domain] for item in group]
            position = bisect.bisect_right(xs, value)
            if len(group) == 1 or position in (0, len(group)):
                anchor = group[0 if position == 0 else -1]
                elapsed = anchor["e"] + (value - anchor[domain]) / 1000
                bound = anchor["bound_us"]
            else:
                left, right = group[position - 1 : position + 1]
                fraction = (value - left[domain]) / (right[domain] - left[domain])
                elapsed = left["e"] + fraction * (right["e"] - left["e"])
                bound = left["bound_us"] * (1 - fraction) + right["bound_us"] * fraction
            if domain == "u":
                bound += 1000
            candidates.append(
                {
                    "elapsed_us": elapsed,
                    "host_segment": first["segment"],
                    "anchor_bound_us": bound,
                    "extrapolated": not inside,
                }
            )
        return candidates[0] if len(candidates) == 1 else None

    def map_array(self, values, domain: str = "m"):
        array = _ints(values)
        shape = array.shape
        flat = array.ravel()
        count = flat.size
        seconds = np.full(count, np.nan, dtype=np.float64)
        bound = np.full(count, np.nan, dtype=np.float64)
        segments = np.zeros(count, dtype=np.int32)
        extrapolated = np.zeros(count, dtype=bool)
        candidate_count = np.zeros(count, dtype=np.uint8)
        groups = self.unix_groups if domain == "u" else self.groups
        for group_index, group in enumerate(groups):
            xs = np.asarray([item[domain] for item in group], dtype=np.int64)
            if np.any(np.diff(xs) <= 0):
                continue
            inside = (flat >= xs[0]) & (flat <= xs[-1])
            outer = (
                (group_index == 0)
                & (flat < xs[0])
                & (flat >= xs[0] - MAX_HOST_EXTRAPOLATION_NS)
            ) | (
                (group_index == len(groups) - 1)
                & (flat > xs[-1])
                & (flat <= xs[-1] + MAX_HOST_EXTRAPOLATION_NS)
            )
            indices = np.flatnonzero(inside | outer)
            if not len(indices):
                continue
            x = (flat[indices] - xs[0]).astype(np.float64) / 1000
            xp = (xs - xs[0]).astype(np.float64) / 1000
            elapsed_points = np.asarray([item["e"] for item in group], dtype=float)
            bound_points = np.asarray([item["bound_us"] for item in group], dtype=float)
            y = np.interp(x, xp, elapsed_points)
            b = np.interp(x, xp, bound_points)
            before = x < xp[0]
            after = x > xp[-1]
            y[before] = elapsed_points[0] + x[before] - xp[0]
            y[after] = elapsed_points[-1] + x[after] - xp[-1]
            seconds[indices] = y / 1e6
            bound[indices] = (b + (1000 if domain == "u" else 0)) / 1e6
            extrapolated[indices] = ~inside[indices]
            segments[indices] = group[0]["segment"]
            candidate_count[indices] += 1
        valid = candidate_count == 1
        seconds[~valid] = np.nan
        bound[~valid] = np.nan
        segments[~valid] = 0
        return seconds.reshape(shape), {
            "valid": valid.reshape(shape),
            "extrapolated": extrapolated.reshape(shape),
            "host_clock_segment": segments.reshape(shape),
            "host_anchor_bound_s": bound.reshape(shape),
        }

    def report(self):
        return {
            "segments": self.groups,
            "jumps": self.jumps,
            "invalid_anchors": self.invalid,
            "jump_detection_threshold_us": self.jump_us,
            "repeated_unix_ticks_coalesced_for_mapping": sum(
                len(raw) - len(unique) for raw, unique in zip(self.groups, self.unix_groups)
            ),
            "interpolation": "linear within segments; <=2 s extrapolation only at outer boundaries",
            "bound_meaning": "conditional host-call bound; excludes device and transport latency",
        }


class SessionClock:
    """Build post-write OpenEarable probe models for an exported session."""

    def __init__(self, source: Path):
        self.source = Path(source).resolve()
        self.session = json.loads((self.source / "session.json").read_text(encoding="utf-8"))
        self.duration_s = float(self.session.get("elapsed_us", 0)) / 1e6
        with (self.source / "research_observations.csv").open(newline="", encoding="utf-8") as stream:
            self.rows = list(csv.DictReader(stream))
        for row in self.rows:
            try:
                row["_data"] = _payload(row)
            except json.JSONDecodeError:
                row["_data"] = {}
        self.host = HostClock(self.rows)
        external = self.session.get("configuration", {}).get("external_recordings", [])
        self.sides = {item.get("device_id"): item.get("side") for item in external}
        self.ear_points: dict[tuple, list[dict]] = defaultdict(list)
        self.rejected_ear_probes: list[dict] = []
        self._build_ear_models()

    def _reject(self, row, reason):
        self.rejected_ear_probes.append(
            {"elapsed_us": int(row.get("elapsed_us") or 0), "reason": reason}
        )

    def _build_ear_models(self):
        seen_exchanges = set()
        for row in self.rows:
            if row.get("event") != "wearable_time_measurement":
                continue
            data = row["_data"]
            if data.get("mode") != "measure_only" or data.get("offset_applied"):
                continue
            selected = [
                sample
                for sample in data.get("samples", [])
                if sample.get("sequence") == data.get("selected_sequence")
            ]
            side = self.sides.get(row.get("device"))
            if (
                not data.get("success")
                or data.get("clock_write_outcome_unknown")
                or len(selected) != 1
                or side not in ("left", "right")
            ):
                self._reject(row, "unsuccessful_or_ambiguous_probe")
                continue
            sample = selected[0]
            try:
                t1, t2, t3, t4 = [
                    int(sample[key])
                    for key in (
                        "t1_phone_unix_us",
                        "t2_device_us",
                        "t3_device_us",
                        "t4_phone_unix_us",
                    )
                ]
                rtt = int(sample["round_trip_us"]) - (t3 - t2)
                wall_change = abs(int(sample.get("phone_wall_clock_change_us", 0)))
                connection_segment = int(data["connection_segment"])
            except (KeyError, TypeError, ValueError):
                self._reject(row, "malformed_probe")
                continue
            if rtt < 0 or t3 < t2 or wall_change > 5000:
                self._reject(row, "invalid_rtt_processing_or_wall_change")
                continue
            host_mid_ns = (t1 + t4) * 500
            mapped = self.host.map_one(
                host_mid_ns, domain="u", hint_elapsed=int(row.get("elapsed_us") or 0)
            )
            if mapped is None:
                self._reject(row, "unmapped_or_ambiguous_host_clock")
                continue
            key = (side, connection_segment, mapped["host_segment"])
            # A reconnect can emit the same selected exchange in two CSV rows.
            # Fit it once; an equal device midpoint from a different exchange
            # still goes through the ambiguity check below.
            exchange = (key, t1, t2, t3, t4, rtt)
            if exchange in seen_exchanges:
                self._reject(row, "duplicate_identical_probe")
                continue
            seen_exchanges.add(exchange)
            self.ear_points[key].append(
                {
                    "device_midpoint_2us": t2 + t3,
                    "phone_minus_device_offset_2us": (t1 - t2) + (t4 - t3),
                    "half_rtt_us": rtt / 2,
                    "elapsed_s": mapped["elapsed_us"] / 1e6,
                    "host_anchor_bound_us": mapped["anchor_bound_us"],
                    "sequence": sample.get("sequence"),
                    "row_elapsed_us": int(row.get("elapsed_us") or 0),
                }
            )
        for key, points in self.ear_points.items():
            points.sort(key=lambda item: item["device_midpoint_2us"])
            if any(
                right["device_midpoint_2us"] <= left["device_midpoint_2us"]
                for left, right in zip(points, points[1:])
            ):
                raise ValueError(f"Ear source clock regression in {key}")

    def available_models(self, side: str):
        return [key for key in self.ear_points if key[0] == side]

    def _ear_candidates(self, side: str, segment=None):
        aliases = {"L": "left", "R": "right", "l": "left", "r": "right"}
        side = aliases.get(side, side)
        candidates = [
            key
            for key in self.ear_points
            if key[0] == side
            and (
                segment is None
                or key[1] == segment
                or (isinstance(segment, (tuple, list)) and key[1:] == tuple(segment))
            )
        ]
        if not candidates:
            raise ValueError(f"No matching ear clock model for {side}; available {self.available_models(side)}")
        return candidates

    def _map_across_segments(self, array: np.ndarray, candidates):
        """Use each connection model within its bounds; mask ambiguous sample times."""
        flat = array.ravel()
        seconds = np.full(flat.size, np.nan)
        matches = np.zeros(flat.size, dtype=np.uint8)
        fields = {
            "extrapolated": False,
            "within_session": False,
            "ear_probe_extrapolated": False,
            "nearest_probe_distance_s": np.nan,
            "estimated_phone_minus_device_us": np.nan,
            "conditional_rtt_and_host_bound_s": np.nan,
            "host_clock_segment": np.int32(0),
        }
        metadata = {name: np.full(flat.size, fill) for name, fill in fields.items()}
        margin_2us = int(MAX_EAR_PROBE_DISTANCE_S * 2e6)
        source2 = flat * 2
        for key in candidates:
            points = self.ear_points[key]
            low = points[0]["device_midpoint_2us"] - margin_2us
            high = points[-1]["device_midpoint_2us"] + margin_2us
            indices = np.flatnonzero((source2 >= low) & (source2 <= high))
            if not len(indices):
                continue
            mapped, segment_meta = self.map_ear_us(key[0], flat[indices], segment=key[1:])
            valid = segment_meta["valid"]
            hits = indices[valid]
            matches[hits] = np.minimum(matches[hits] + 1, 2)
            seconds[hits] = mapped[valid]
            for name in fields:
                metadata[name][hits] = segment_meta[name][valid]
        valid = matches == 1
        seconds[~valid] = np.nan
        for name, fill in fields.items():
            metadata[name][~valid] = fill
        metadata = {name: values.reshape(array.shape) for name, values in metadata.items()}
        metadata.update({
            "valid": valid.reshape(array.shape),
            "source_connection_segment": None,
            "mapping_kind": "post_write_ear_probe_piecewise_software_estimate",
            "hardware_validated": False,
            "physical_sample_accuracy_s": None,
        })
        return seconds.reshape(array.shape), metadata

    def map_ear_us(self, side: str, array_int64, segment=None):
        array = _ints(array_int64)
        if not array.size:
            empty_bool = np.zeros(array.shape, dtype=bool)
            empty_float = np.full(array.shape, np.nan, dtype=np.float64)
            return empty_float, {
                "valid": empty_bool,
                "extrapolated": empty_bool,
                "within_session": empty_bool,
                "nearest_probe_distance_s": empty_float,
                "conditional_rtt_and_host_bound_s": empty_float,
                "source_connection_segment": None,
                "host_clock_segment": np.zeros(array.shape, dtype=np.int32),
            }
        if array.max() > np.iinfo(np.int64).max // 1000 or array.min() < 0:
            raise ValueError("Unsupported OpenEarable source timestamp")
        candidates = self._ear_candidates(side, segment)
        if len(candidates) > 1:
            return self._map_across_segments(array, candidates)
        key = candidates[0]
        points = self.ear_points[key]
        source2 = array.ravel() * 2
        probe2 = np.asarray(
            [point["device_midpoint_2us"] for point in points], dtype=np.int64
        )
        x = (source2 - probe2[0]).astype(np.float64) / 2
        xp = (probe2 - probe2[0]).astype(np.float64) / 2
        offsets = np.interp(
            x,
            xp,
            np.asarray([point["phone_minus_device_offset_2us"] for point in points]) / 2,
        )
        half_rtt = np.interp(
            x, xp, np.asarray([point["half_rtt_us"] for point in points])
        )
        positions = np.searchsorted(xp, x)
        left = np.clip(positions - 1, 0, len(xp) - 1)
        right = np.clip(positions, 0, len(xp) - 1)
        nearest = np.minimum(abs(x - xp[left]), abs(x - xp[right])) / 1e6
        ear_extrapolated = (source2 < probe2[0]) | (source2 > probe2[-1])
        unix_ns = array.ravel() * 1000 + np.rint(offsets * 1000).astype(np.int64)
        seconds, host_meta = self.host.map_array(unix_ns.reshape(array.shape), "u")
        valid = (
            host_meta["valid"]
            & (nearest.reshape(array.shape) <= MAX_EAR_PROBE_DISTANCE_S)
            & (host_meta["host_clock_segment"] == key[2])
        )
        seconds = np.where(valid, seconds, np.nan)
        within = valid & (seconds >= 0) & (seconds <= self.duration_s)
        metadata = {
            "valid": valid,
            "extrapolated": ear_extrapolated.reshape(array.shape)
            | host_meta["extrapolated"],
            "within_session": within,
            "ear_probe_extrapolated": ear_extrapolated.reshape(array.shape),
            "nearest_probe_distance_s": nearest.reshape(array.shape),
            "estimated_phone_minus_device_us": offsets.reshape(array.shape),
            "conditional_rtt_and_host_bound_s": half_rtt.reshape(array.shape) / 1e6
            + host_meta["host_anchor_bound_s"]
            + 0.5e-9,
            "host_clock_segment": host_meta["host_clock_segment"],
            "source_connection_segment": key[1],
            "mapping_kind": "post_write_ear_probe_piecewise_software_estimate",
            "hardware_validated": False,
            "physical_sample_accuracy_s": None,
        }
        return seconds, metadata

    def report(self):
        return plain(
            {
                "session_id": self.session.get("session_id"),
                "session_duration_s": self.duration_s,
                "target_axis": "capture_session_monotonic elapsed seconds",
                "host_clock": self.host.report(),
                "ear_models": [
                    {
                        "side": key[0],
                        "connection_segment": key[1],
                        "host_clock_segment": key[2],
                        "points": points,
                    }
                    for key, points in self.ear_points.items()
                ],
                "rejected_ear_probes": self.rejected_ear_probes,
                "mapping_kind": "software clock mapping only; no waveform correlation",
                "hardware_shared_clock": False,
                "hardware_validated": False,
                "cross_device_accuracy_us": None,
                "max_ear_probe_distance_s": MAX_EAR_PROBE_DISTANCE_S,
                "max_host_outer_extrapolation_s": MAX_HOST_EXTRAPOLATION_NS / 1e9,
                "ear_connection_segment_policy": "map only when exactly one bounded probe model supports the sample",
                "source_timestamps_preserved_as_integers": True,
            }
        )

