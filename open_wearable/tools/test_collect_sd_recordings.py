import json
import tempfile
import subprocess
import sys
import unittest
from pathlib import Path

from collect_sd_recordings import CollectionError, collect


class CollectionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.phone = self.root / 'phone'
        self.sd = self.root / 'sd'
        self.phone.mkdir()
        self.sd.mkdir()
        self.session = {'session_id': 'S001', 'configuration': {'external_recordings': [
            {'device_id': 'EAR-L', 'device_name': 'Left ear', 'side': 'left', 'filename_prefix': 'S001_L_',
             'filename_pattern': 'S001_L_*.oe', 'storage': 'earbud_sd', 'file_write_verified': False},
            {'device_id': 'EAR-R', 'device_name': 'Right ear', 'side': 'right', 'filename_prefix': 'S001_R_',
             'filename_pattern': 'S001_R_*.oe', 'storage': 'earbud_sd', 'file_write_verified': False}]}}
        self.save_session()

    def save_session(self):
        (self.phone / 'session.json').write_text(json.dumps(self.session))

    def test_split_files_copy_hash_idempotence_and_no_personal_paths(self):
        before = (self.phone / 'session.json').read_bytes()
        for name in ('S001_L_001.oe', 'S001_L_002.oe', 'S001_R_001.oe'):
            (self.sd / name).write_bytes(name.encode())
        (self.sd / 'OTHER.oe').write_bytes(b'not part of session')
        report = collect(self.phone, [self.sd])
        self.assertEqual(report['status'], 'all_expected_prefixes_collected')
        self.assertEqual(report['copied_this_run'], 3)
        self.assertEqual(len(report['files']), 3)
        self.assertEqual(report['ignored_unmatched_files_this_run'], 1)
        for record in report['files']:
            self.assertEqual((self.phone / record['relative_path']).read_bytes(),
                             (self.sd / record['source_basename']).read_bytes())
            self.assertTrue(record['copy_verified'])
            self.assertFalse(record['device_identity_verified'])
        self.assertNotIn(str(self.root), json.dumps(report))
        self.assertFalse(report['sampling_alignment_validated'])
        second = collect(self.phone, [self.sd])
        self.assertEqual(second['copied_this_run'], 0)
        self.assertEqual(len(second['files']), 3)
        self.assertEqual((self.phone / 'session.json').read_bytes(), before)

    def test_missing_ear_then_second_invocation_completes(self):
        (self.sd / 'S001_L_001.oe').write_bytes(b'left')
        report = collect(self.phone, [self.sd])
        self.assertEqual(report['status'], 'missing_expected_recordings')
        self.assertEqual(report['missing_recordings'][0]['side'], 'right')
        second = self.root / 'second_sd'
        second.mkdir()
        (second / 'S001_R_001.oe').write_bytes(b'right')
        report = collect(self.phone, [second])
        self.assertEqual(report['status'], 'all_expected_prefixes_collected')
        self.assertEqual(len(report['files']), 2)

    def test_existing_different_destination_is_not_overwritten(self):
        (self.sd / 'S001_L_001.oe').write_bytes(b'new')
        target = self.phone / 'earable_sd/left/S001_L_001.oe'
        target.parent.mkdir(parents=True)
        target.write_bytes(b'keep')
        with self.assertRaises(CollectionError): collect(self.phone, [self.sd])
        self.assertEqual(target.read_bytes(), b'keep')

    def test_conflicting_same_name_from_two_sources_copies_nothing(self):
        other = self.root / 'other'; other.mkdir()
        (self.sd / 'S001_L_001.oe').write_bytes(b'left')
        (other / 'S001_L_001.oe').write_bytes(b'wrong')
        with self.assertRaises(CollectionError): collect(self.phone, [self.sd, other])
        self.assertFalse((self.phone / 'earable_sd').exists())

    def test_source_and_destination_symlinks_rejected(self):
        real = self.root / 'real.oe'; real.write_bytes(b'data')
        link = self.sd / 'S001_L_001.oe'; link.symlink_to(real)
        with self.assertRaises(CollectionError): collect(self.phone, [self.sd])
        link.unlink(); link.write_bytes(b'data')
        outside = self.root / 'outside'; outside.mkdir()
        (self.phone / 'earable_sd').symlink_to(outside, target_is_directory=True)
        with self.assertRaises(CollectionError): collect(self.phone, [self.sd])
        self.assertEqual(list(outside.iterdir()), [])

    def test_prefix_escape_and_ambiguity_rejected(self):
        entries = self.session['configuration']['external_recordings']
        entries[0]['filename_prefix'] = '../escape'
        entries[0].pop('filename_pattern')
        self.save_session()
        with self.assertRaises(CollectionError): collect(self.phone, [self.sd])
        entries[0]['filename_prefix'] = 'S001_'
        self.save_session()
        with self.assertRaises(CollectionError): collect(self.phone, [self.sd])

    def test_tampered_prior_copy_is_not_silently_accepted(self):
        (self.sd / 'S001_L_001.oe').write_bytes(b'original')
        collect(self.phone, [self.sd])
        (self.phone / 'earable_sd/left/S001_L_001.oe').write_bytes(b'tampered')
        with self.assertRaises(CollectionError): collect(self.phone, [self.sd])

    def test_cli_exit_status_reports_missing_complete_and_error(self):
        script = Path(__file__).with_name('collect_sd_recordings.py')
        command = [sys.executable, str(script), str(self.phone), str(self.sd)]
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn('Missing: left', result.stdout)
        self.assertIn('Missing: right', result.stdout)
        for name in ('S001_L_001.oe', 'S001_R_001.oe'):
            (self.sd / name).write_bytes(b'data')
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0)
        (self.sd / 'S001_L_001.oe').write_bytes(b'changed')
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn('refusing to overwrite', result.stderr)

    def test_manifest_path_escape_is_rejected(self):
        (self.sd / 'S001_L_001.oe').write_bytes(b'original')
        collect(self.phone, [self.sd])
        path = self.phone / 'collected_sd_manifest.json'
        manifest = json.loads(path.read_text())
        manifest['files'][0]['relative_path'] = '../outside.oe'
        path.write_text(json.dumps(manifest))
        with self.assertRaises(CollectionError): collect(self.phone, [self.sd])


if __name__ == '__main__':
    unittest.main()
