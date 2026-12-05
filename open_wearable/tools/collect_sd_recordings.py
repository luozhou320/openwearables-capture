#!/usr/bin/env python3
"""Copy earbud SD files into a phone session using saved filename prefixes.

Usage: python3 tools/collect_sd_recordings.py PHONE_SESSION SD_DIR [SD_DIR ...]
No signal parsing or timing calibration. Originals and session.json are untouched.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import stat
import tempfile
from datetime import datetime, timezone
from pathlib import Path

MANIFEST = 'collected_sd_manifest.json'
PREFIX = re.compile(r'[A-Za-z0-9][A-Za-z0-9_.-]{0,119}\Z')


class CollectionError(ValueError):
    pass


def safe_path(path: Path) -> Path:
    """Reject symlinks in every existing path component, without resolving them."""
    path = Path(os.path.abspath(path))
    for part in reversed((path, *path.parents)):
        if part.is_symlink():
            raise CollectionError(f'Symlinks are not allowed: {part.name}')
    return path


def digest(path: Path) -> tuple[str, int]:
    safe_path(path)
    fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
    with os.fdopen(fd, 'rb') as f:
        before = os.fstat(f.fileno())
        if not stat.S_ISREG(before.st_mode):
            raise CollectionError(f'Not a regular file: {path.name}')
        sha = hashlib.sha256()
        for block in iter(lambda: f.read(1024 * 1024), b''):
            sha.update(block)
        after = os.fstat(f.fileno())
    if (before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
        raise CollectionError(f'Source changed while reading: {path.name}')
    return sha.hexdigest(), after.st_size


def folder(entry: dict) -> str:
    if entry.get('side') in ('left', 'right'):
        return entry['side']
    device = str(entry.get('device_id') or '')
    name = re.sub(r'[^A-Za-z0-9_.-]', '_', device).strip('.')[:48] or 'unknown'
    return 'device-' + name + '-' + hashlib.sha256(device.encode()).hexdigest()[:8]


def expected_entries(session: dict) -> dict[str, dict]:
    entries = session.get('configuration', {}).get('external_recordings', [])
    if not isinstance(entries, list):
        raise CollectionError('configuration.external_recordings must be a list')
    expected = {}
    for entry in entries:
        if not isinstance(entry, dict):
            raise CollectionError('Each external_recordings entry must be an object')
        if entry.get('storage') != 'earbud_sd':
            continue
        prefix = entry.get('filename_prefix')
        if not isinstance(prefix, str) or not PREFIX.fullmatch(prefix):
            raise CollectionError('Each earbud must have a nonempty, safe filename_prefix')
        if entry.get('filename_pattern', prefix + '*.oe') != prefix + '*.oe':
            raise CollectionError('filename_pattern must be filename_prefix followed by *.oe')
        if entry.get('side') not in ('left', 'right', None):
            raise CollectionError('side must be left, right, or null')
        if prefix in expected:
            raise CollectionError(f'Duplicate expected prefix: {prefix}')
        expected[prefix] = entry
    if not expected:
        raise CollectionError('session.json has no earbud_sd external_recordings entries')
    prefixes = list(expected)
    for i, first in enumerate(prefixes):
        for second in prefixes[i+1:]:
            if first.startswith(second) or second.startswith(first):
                raise CollectionError(f'Ambiguous overlapping prefixes: {first}, {second}')
    return expected


def find_files(roots: list[Path], session_dir: Path):
    seen = set()
    for supplied in roots:
        root = safe_path(supplied)
        if not root.is_dir():
            raise CollectionError(f'SD input is not a directory: {root.name}')
        # Never discover already collected files as their own originals.
        if root == session_dir or session_dir in root.parents or root in session_dir.parents:
            raise CollectionError('SD input and phone session directories must be separate')
        for directory, dirs, files in os.walk(root, followlinks=False):
            for name in dirs + files:
                if (Path(directory) / name).is_symlink():
                    raise CollectionError(f'Symlinks are not allowed in SD input: {name}')
            for name in files:
                if name.lower().endswith('.oe'):
                    path = safe_path(Path(directory) / name)
                    if path not in seen:
                        seen.add(path)
                        yield path


def collect(session_dir: Path, sd_dirs: list[Path]) -> dict:
    session_dir = safe_path(session_dir)
    session_path = safe_path(session_dir / 'session.json')
    with session_path.open(encoding='utf-8') as f:
        session = json.load(f)
    expected = expected_entries(session)
    manifest_path = safe_path(session_dir / MANIFEST)
    records: dict[str, dict] = {}
    # A later invocation may supply the other ear. Previously verified copies
    # count only after their manifest association and current hash are checked.
    if manifest_path.exists():
        previous = json.loads(manifest_path.read_text(encoding='utf-8'))
        if previous.get('tool') != 'collect_sd_recordings' or previous.get('session_id') != session.get('session_id'):
            raise CollectionError('Existing collection manifest belongs to a different session/tool')
        for record in previous.get('files', []):
            prefix = record.get('filename_prefix')
            if prefix not in expected:
                raise CollectionError('Existing manifest contains an unexpected prefix')
            if (record.get('device_id'), record.get('side')) != (expected[prefix].get('device_id'), expected[prefix].get('side')):
                raise CollectionError('Existing manifest association differs from session metadata')
            name = record.get('source_basename', '')
            if Path(name).name != name or not name.startswith(prefix) or not name.lower().endswith('.oe'):
                raise CollectionError('Unsafe source basename in existing manifest')
            relative = Path('earable_sd') / folder(expected[prefix]) / name
            if record.get('relative_path') != relative.as_posix():
                raise CollectionError('Existing manifest has an unexpected destination path')
            sha, size = digest(session_dir / relative)
            if sha != record.get('sha256') or size != record.get('size_bytes'):
                raise CollectionError(f'Previously collected copy changed: {name}')
            records[relative.as_posix()] = record

    plans = {}
    ignored_count = 0
    for source in find_files(sd_dirs, session_dir):
        matching = [prefix for prefix in expected if source.name.startswith(prefix)]
        if not matching:
            ignored_count += 1
            continue
        prefix = matching[0]
        entry = expected[prefix]
        relative = Path('earable_sd') / folder(entry) / source.name
        destination = safe_path(session_dir / relative)
        sha, size = digest(source)
        if size == 0:
            raise CollectionError(f'Matching SD file is empty: {source.name}')
        previous_plan = plans.get(relative.as_posix())
        if previous_plan and previous_plan['sha256'] != sha:
            raise CollectionError(f'Different source files have the same destination name: {source.name}')
        if destination.exists() and digest(destination) != (sha, size):
            raise CollectionError(f'Destination differs; refusing to overwrite: {source.name}')
        plans[relative.as_posix()] = {
            'source': source, 'destination': destination, 'relative_path': relative.as_posix(),
            'source_basename': source.name, 'sha256': sha, 'size_bytes': size,
            'filename_prefix': prefix, 'device_id': entry.get('device_id'),
            'device_name': entry.get('device_name'), 'side': entry.get('side'),
            'association_basis': 'session_filename_prefix_only',
            'device_identity_verified': False, 'copy_verified': True,
            'sampling_alignment_validated': False,
        }
    # All conflicts are checked before copying any new files.
    copied = 0
    for key, plan in plans.items():
        source, destination = plan['source'], plan['destination']
        destination.parent.mkdir(parents=True, exist_ok=True)
        safe_path(destination.parent)
        if not destination.exists():
            fd, temporary = tempfile.mkstemp(prefix='.sd-copy-', dir=destination.parent)
            temporary = Path(temporary)
            try:
                with os.fdopen(fd, 'wb') as output:
                    source_fd = os.open(source, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
                    with os.fdopen(source_fd, 'rb') as original:
                        shutil.copyfileobj(original, output, 1024 * 1024)
                    output.flush()
                    os.fsync(output.fileno())
                if digest(temporary) != (plan['sha256'], plan['size_bytes']):
                    raise CollectionError(f'Source changed during copy: {source.name}')
                # Hard link installs the verified temporary file atomically and
                # fails if a destination appeared; never overwrite an original.
                try:
                    os.link(temporary, destination)
                    copied += 1
                except FileExistsError:
                    pass
            finally:
                temporary.unlink(missing_ok=True)
        if digest(destination) != (plan['sha256'], plan['size_bytes']):
            raise CollectionError(f'Copy verification failed: {source.name}')
        records[key] = {k: v for k, v in plan.items() if k not in ('source', 'destination')}
    present = {r['filename_prefix'] for r in records.values()}
    missing = [{'device_id': e.get('device_id'), 'side': e.get('side'), 'filename_prefix': p}
               for p, e in expected.items() if p not in present]
    report = {
        'tool': 'collect_sd_recordings', 'schema_version': 1,
        'session_id': session.get('session_id'),
        'updated_utc': datetime.now(timezone.utc).isoformat(),
        'status': 'missing_expected_recordings' if missing else 'all_expected_prefixes_collected',
        'copied_this_run': copied, 'ignored_unmatched_files_this_run': ignored_count,
        'expected_recordings': [{'device_id': e.get('device_id'), 'side': e.get('side'),
                                 'filename_prefix': p} for p, e in expected.items()],
        'missing_recordings': missing, 'files': sorted(records.values(), key=lambda r:r['relative_path']),
        'copy_verified': bool(records), 'sampling_alignment_validated': False,
        'hardware_shared_clock': False,
        'limits': ['Association is based on session filename prefixes; file headers and hardware identity are not checked.',
                   'SHA-256 verifies copied bytes, not SD write completeness, sensor rates, or sampling synchronization.',
                   'All matching split files provided to the tool are included; an unavailable split file cannot be detected.'],
    }
    fd, temporary = tempfile.mkstemp(prefix='.sd-manifest-', dir=session_dir)
    temporary = Path(temporary)
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            json.dump(report, f, indent=2, ensure_ascii=False)
            f.write('\n')
            f.flush()
            os.fsync(f.fileno())
        safe_path(manifest_path)
        os.replace(temporary, manifest_path)
    finally:
        temporary.unlink(missing_ok=True)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('phone_session', type=Path)
    parser.add_argument('sd_directories', type=Path, nargs='+')
    args = parser.parse_args()
    try:
        report = collect(args.phone_session, args.sd_directories)
    except (CollectionError, OSError, json.JSONDecodeError) as error:
        parser.exit(2, f'Collection failed: {error}\n')
    print(f"{report['status']}: {len(report['files'])} files verified, {report['copied_this_run']} copied this run.")
    for missing in report['missing_recordings']:
        print(f"Missing: {missing['side'] or missing['device_id']} ({missing['filename_prefix']}*.oe)")
    return 1 if report['missing_recordings'] else 0


if __name__ == '__main__':
    raise SystemExit(main())
