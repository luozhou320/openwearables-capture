import csv
import json
import tempfile
import unittest
from pathlib import Path
from align_session import HostClock, relative_fit, fitted_host, load_markers, align_session, align_observations, align_audio, map_audio_frame


def anchor(m, e, u=None, bound=1000):
    return {'event':'clock_anchor','values_json':json.dumps({
        'host_monotonic_ns':m,'host_unix_ns':u if u is not None else 1794000000000000000+m,
        'elapsed_us_before':e-bound,'elapsed_us_after':e+bound})}


class AlignmentTests(unittest.TestCase):
    def test_host_call_bounds_and_midpoint(self):
        h=HostClock([anchor(10_000_000_000,0),anchor(20_000_000_000,10_000_000)])
        m=h.map(15_000_000_000)
        self.assertEqual(m['elapsed_us'],5_000_000)
        self.assertEqual(m['anchor_bound_us'],1000)
        self.assertTrue(h.map(9_000_000_000)['extrapolated'])
        self.assertIsNone(h.map(7_000_000_000))

    def test_wall_jump_does_not_interpolate_across_gap(self):
        base=1794000000000000000
        h=HostClock([anchor(0,0,base),anchor(10_000_000_000,10_000_000,base+10_000_000_000),
                     anchor(20_000_000_000,20_000_000,base+80_000_000_000),
                     anchor(30_000_000_000,30_000_000,base+90_000_000_000)])
        self.assertEqual(len(h.groups),2)
        self.assertIsNone(h.map(15_000_000_000))
        self.assertEqual(h.map(25_000_000_000)['elapsed_us'],25_000_000)
        self.assertIn('wall_clock_jump',h.jumps[0]['reasons'])

    def test_boottime_vs_dart_suspend_is_split(self):
        h=HostClock([anchor(0,0),anchor(10_000_000_000,10_000_000),
                     anchor(40_000_000_000,20_000_000)])
        self.assertIn('boottime_vs_session_jump',h.jumps[0]['reasons'])
        self.assertIsNone(h.map(20_000_000_000))

    def test_known_relative_drift_ignores_late_first_batch_and_keeps_ns(self):
        x0=848000000000000003; y0=300000000000003
        p=[]
        for i in range(401):
            x=x0+i*500_000_000
            delay=100_000_000+(i%5)*2_000_000
            if i==0: delay+=9_000_000_000
            y=y0+round((x-x0)*1.00012)+delay
            p.append((x,y))
        model=relative_fit(p)
        self.assertAlmostEqual(model['relative_drift_ppm'],120,delta=1)
        self.assertEqual(model['source_origin_ns'],x0)
        self.assertIsInstance(model['source_origin_ns'],int)
        mapped=fitted_host(model,x0+100_000_000_007)
        expected=y0+round(100_000_000_007*1.00012)+100_000_000
        self.assertAlmostEqual(mapped,expected,delta=2000)
        self.assertIsNone(model['transport_latency_us'])
        self.assertFalse(model['hardware_validated'])

    def test_insufficient_pairs_never_fabricates_drift(self):
        self.assertIsNone(relative_fit([(100,200)]))
        self.assertIsNone(relative_fit([(100,200),(101,201),(102,202)]))

    def test_marker_validation_is_not_training_or_hardware_claim(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp)/'markers.csv'
            p.write_text('stream,segment,source_time_us,reference_elapsed_us,event_id,role\n'
                         'polar_ecg,1,1000000,1100000,a,train\n'
                         'polar_ecg,1,2000000,2100100,b,train\n'
                         'polar_ecg,1,3000000,3100250,c,validate\n')
            m=load_markers(p)[('polar_ecg','1')]
            self.assertEqual(m['train_residual_us']['max'],0)
            self.assertAlmostEqual(m['validation_residual_us']['median'],50)
            self.assertFalse(m['hardware_validated'])
            p.write_text(p.read_text().replace('c,validate','a,validate'))
            with self.assertRaises(ValueError): load_markers(p)

    def test_wearable_uses_measure_only_not_prewrite_offset(self):
        base=1794000000000000
        host=HostClock([anchor(0,0,base*1000),anchor(20_000_000_000,20_000_000,(base+20_000_000)*1000)])
        selected={'sequence':1,'t1_phone_unix_us':base+8999900,
            't4_phone_unix_us':base+9000200,'t2_device_us':10000000,
            't3_device_us':10000100,'transport_round_trip_us':200,'phone_wall_clock_change_us':0}
        rows=[{'elapsed_us':'9100000','event':'wearable_time_measurement','device':'ear',
            'values_json':json.dumps({'mode':'measure_only','success':True,'offset_applied':False,
                'connection_segment':1,'selected_sequence':1,'samples':[selected]})},
            {'elapsed_us':'9200000','event':'wearable_time_measurement','device':'ear',
            'values_json':json.dumps({'mode':'offset_write','success':True,'offset_applied':True,
                'connection_segment':1,'selected_sequence':1,'samples':[{**selected,'t2_device_us':0}]})},
            {'elapsed_us':'5200000','event':'sensor_sample','device':'ear','device_timestamp':'6000000',
                'timestamp_exponent':'-6','connection_segment':'1'},
            {'elapsed_us':'6000000','event':'sensor_sample','device':'ear','device_timestamp':'6000000',
                'timestamp_exponent':'-6','connection_segment':'2'}]
        with tempfile.TemporaryDirectory() as tmp:
            result=align_observations(rows,Path(tmp),host,{})
            with (Path(tmp)/'wearable_aligned.csv').open() as f: data=list(csv.DictReader(f))
            self.assertEqual(float(data[0]['derived_elapsed_us']),5000000)
            self.assertEqual(data[1]['derived_elapsed_us'],'')
            self.assertEqual(result['wearables']['mapped_counts']['four_timestamp_offset_estimate'],1)

    def test_audio_maps_only_anchored_frame_interval(self):
        host=HostClock([anchor(0,0),anchor(10_000_000_000,10_000_000)])
        rows=[]
        for frame in (50,100,150):
            rows.append({'event':'audio_timestamp_anchor','values_json':json.dumps({
                'event':'audio_timestamp_anchor','record_id':'wav','segment':0,'recording_path':'x.wav',
                'mapping_status':'anchored_assuming_no_overrun','file_frame_position':frame,
                'host_monotonic_ns':2_000_000_000+frame*1_000_000,'sample_rate_hz':1000,
                'file_frames_written':200})})
        rows.append({'event':'audio_timing_unavailable','values_json':json.dumps({
            'event':'audio_timing_unavailable','record_id':'wav','segment':1,
            'mapping_status':'unanchored'})})
        with tempfile.TemporaryDirectory() as tmp:
            reports=align_audio(rows,Path(tmp),Path(tmp),host,{},export_audio_frames=True)
            self.assertEqual(reports[1]['status'],'unanchored')
            with next(Path(tmp).glob('audio_*_frames_aligned.csv')).open() as f: frames=list(csv.DictReader(f))
            self.assertEqual(len(frames),101)
            self.assertEqual(frames[0]['file_frame'],'50')
            self.assertEqual(frames[-1]['file_frame'],'150')
            self.assertEqual(float(frames[0]['derived_elapsed_us']),2050000)

    def test_audio_invalidates_entire_segment_and_default_is_compact(self):
        host=HostClock([anchor(0,0),anchor(10_000_000_000,10_000_000)])
        rows=[{'event':'audio_timestamp_anchor','values_json':json.dumps({
            'event':'audio_timestamp_anchor','record_id':'wav','segment':0,
            'mapping_status':'anchored_assuming_no_overrun','file_frame_position':frame,
            'host_monotonic_ns':2_000_000_000+frame*1_000_000,'sample_rate_hz':1000})} for frame in (0,100)]
        with tempfile.TemporaryDirectory() as tmp:
            reports=align_audio(rows,Path(tmp),Path(tmp),host,{})
            self.assertTrue(list(Path(tmp).glob('audio_*_intervals.csv')))
            self.assertFalse(list(Path(tmp).glob('audio_*_frames_aligned.csv')))
            self.assertAlmostEqual(map_audio_frame(reports[0]['intervals'],50,host)['elapsed_us'],2050000)
            self.assertIsNone(map_audio_frame(reports[0]['intervals'],101,host))
        rows.append({'event':'audio_timing_unavailable','values_json':json.dumps({
            'event':'audio_timing_unavailable','record_id':'wav','segment':0,
            'invalidates_segment':True,'write_error':'disk write failed'})})
        with tempfile.TemporaryDirectory() as tmp:
            report=align_audio(rows,Path(tmp),Path(tmp),host,{})[0]
            self.assertEqual(report['status'],'invalidated')
            self.assertEqual(report['intervals'],[])
            self.assertEqual(report['file_completeness'],'unknown_write_error')
            self.assertFalse(list(Path(tmp).glob('audio_*')))

    def test_elastech_markers_calibrate_receipt_not_hardware_sample_time(self):
        marker={('elastech','1'):{'status':'physical_reference_affine_estimate',
            'source_origin_us':0,'slope':1,'intercept_us':-20000}}
        rows=[{'event':'elastech_frame','elapsed_us':'100000','stretch_raw':'1234'}]
        with tempfile.TemporaryDirectory() as tmp:
            align_observations(rows,Path(tmp),HostClock([]),marker)
            with (Path(tmp)/'elastech_aligned.csv').open() as f: row=next(csv.DictReader(f))
            self.assertEqual(row['derived_elapsed_us'],'100000')
            self.assertEqual(float(row['calibrated_elapsed_us']),80000)
            self.assertIn('not_sample_timestamp',row['calibration_method'])

    def test_full_export_reconnect_source_precision_belt_and_audio_fail_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            source=Path(tmp)/'original'; source.mkdir();out=Path(tmp)/'derived'
            (source/'session.json').write_text(json.dumps({'schema_version':4,'session_id':'fixture'}))
            rows=[]
            for i in range(5):
                a=anchor(i*10_000_000_000,i*10_000_000)
                rows.append({'elapsed_us':i*10_000_000,**a})
            rows += [{'elapsed_us':100,'event':'elastech_frame','stretch_raw':'12345'},
                     {'elapsed_us':200,'event':'audio_segment_start','values_json':json.dumps({'record_id':'test','segment':0,'mapping_status':'unanchored'})}]
            fields=['elapsed_us','event','values_json','stretch_raw','device']
            with (source/'research_observations.csv').open('w') as f:
                w=csv.DictWriter(f,fields);w.writeheader();w.writerows(rows)
            x0=848000000000000003
            pf=['elapsed_us','host_monotonic_ns','host_unix_ns','connection_segment','batch_index','sample_index','device_timestamp_ns','ecg_uv']
            for stream in ('ecg','acc'):
                with (source/f'polar_{stream}.csv').open('w') as f:
                    w=csv.DictWriter(f,pf);w.writeheader()
                    for seg in (1,2):
                        for i in range(12):
                            w.writerow({'elapsed_us':seg*10_000_000+i*500_000,
                                'host_monotonic_ns':seg*10_000_000_000+i*500_000_000,
                                'host_unix_ns':1794000000000000000+seg*10_000_000_000+i*500_000_000,
                                'connection_segment':seg,'batch_index':i,'sample_index':0,
                                'device_timestamp_ns':x0+i*500_000_000,'ecg_uv':5})
            before={p.name:p.read_bytes() for p in source.iterdir()}
            report=align_session(source,out)
            self.assertEqual(len(report['polar']),2)
            self.assertFalse(report['hardware_validated'])
            self.assertEqual(report['audio'][0]['status'],'unanchored')
            self.assertEqual(report['observations']['elastech']['method'],'receipt_only')
            self.assertFalse(list(out.glob('audio_*_frames_aligned.csv')))
            with (out/'polar_ecg_aligned.csv').open() as f: first=next(csv.DictReader(f))
            self.assertEqual(first['device_timestamp_ns'],str(x0))
            self.assertEqual(first['batch_receipt_elapsed_us'],'10000000')
            self.assertNotEqual(first['derived_elapsed_us'],'')
            self.assertEqual(before,{p.name:p.read_bytes() for p in source.iterdir()})
            with self.assertRaises(ValueError): align_session(source,out)
            with self.assertRaises(ValueError): align_session(source,source/'derived')


if __name__=='__main__': unittest.main()
