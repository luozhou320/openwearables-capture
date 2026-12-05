#!/usr/bin/env python3
"""Non-destructive, unvalidated clock-domain estimates for OpenWearables exports.

Run: python3 tools/align_session.py SESSION_DIR --output NEW_OUTPUT_DIR
Optional physical references: --markers markers.csv. No third-party dependencies.
All absolute nanoseconds are parsed as integers; fitting uses centered differences.
"""
from __future__ import annotations
import argparse
import bisect
import csv
import hashlib
import json
import statistics as st
from collections import defaultdict
from pathlib import Path


def quantile(values, q):
    if not values:
        return None
    a = sorted(values)
    f = (len(a) - 1) * q
    i = int(f)
    return a[i] + (a[min(i + 1, len(a)-1)] - a[i]) * (f-i)


def stats(values):
    a = list(values)
    return {'n': len(a), 'min': min(a) if a else None, 'p05': quantile(a, .05),
            'median': quantile(a, .5), 'p95': quantile(a, .95),
            'max': max(a) if a else None}


def payload(row):
    return json.loads(row.get('values_json') or '{}')


def read_csv(path):
    if not path.exists():
        return []
    with path.open(newline='') as f:
        return list(csv.DictReader(f))


def write_csv(path, fields, rows):
    with path.open('w', newline='') as f:
        writer = csv.DictWriter(f, fields, extrasaction='ignore')
        writer.writeheader()
        writer.writerows(rows)


def rounded(value):
    return '' if value is None else round(value, 3)


class HostClock:
    """Piecewise linear anchors with no interpolation across detected jumps.

    Midpoints estimate the native read's Dart coordinate; half call width is a
    conditional timing bound, not sensor acquisition accuracy. Extrapolation is
    limited to 2 seconds at the *outer* boundaries, never across an internal gap.
    """
    def __init__(self, observations, jump_us=50000):
        self.groups = []
        self.jump_us = jump_us
        self.jumps = []
        self.invalid = 0
        previous = None
        for row in observations:
            if row['event'] != 'clock_anchor':
                continue
            d = payload(row)
            try:
                before, after = int(d['elapsed_us_before']), int(d['elapsed_us_after'])
                m, u = int(d['host_monotonic_ns']), int(d['host_unix_ns'])
                if after < before:
                    raise ValueError('reversed call bounds')
            except (KeyError, ValueError, TypeError):
                self.invalid += 1
                continue
            a = {'m': m, 'u': u, 'e': (before+after)/2,
                 'before': before, 'after': after,
                 'bound_us': (after-before)/2 + int(d.get('host_monotonic_spread_ns', 0))/2000}
            reasons = []
            if previous is not None:
                dm = (m-previous['m'])/1000
                de = a['e']-previous['e']
                du = (u-previous['u'])/1000
                threshold = jump_us + a['bound_us'] + previous['bound_us']
                if dm <= 0 or de <= 0:
                    reasons.append('nonmonotonic_anchor')
                if abs(dm-de) > threshold:
                    reasons.append('boottime_vs_session_jump')
                if abs(du-dm) > threshold:
                    reasons.append('wall_clock_jump')
            if previous is None or reasons:
                self.groups.append([])
                if reasons:
                    self.jumps.append({'after_elapsed_us': previous['e'],
                                       'before_elapsed_us': a['e'], 'reasons': reasons})
            a['segment'] = len(self.groups)
            self.groups[-1].append(a)
            previous = a

    def map(self, value, domain='m', hint_elapsed=None):
        if not self.groups:
            return None
        candidates = []
        for group in self.groups:
            first, last = group[0], group[-1]
            lo, hi = first[domain], last[domain]
            inside = lo <= value <= hi
            outer = ((group is self.groups[0] and value < lo and lo-value <= 2_000_000_000)
                     or (group is self.groups[-1] and value > hi and value-hi <= 2_000_000_000))
            if not inside and not outer:
                continue
            if hint_elapsed is not None and not first['e']-2e6 <= hint_elapsed <= last['e']+2e6:
                continue
            xs = [a[domain] for a in group]
            i = bisect.bisect_right(xs, value)
            if len(group) == 1 or i == 0 or i == len(group):
                a = group[0 if i == 0 else -1]
                e = a['e'] + (value-a[domain])/1000
                bound = a['bound_us']
            else:
                a, b = group[i-1:i+1]
                frac = (value-a[domain])/(b[domain]-a[domain])
                e = a['e'] + frac*(b['e']-a['e'])
                bound = a['bound_us']*(1-frac)+b['bound_us']*frac
            if domain == 'u':
                bound += 1000  # System.currentTimeMillis has millisecond granularity.
            candidates.append({'elapsed_us': e, 'host_segment': first['segment'],
                               'anchor_bound_us': bound, 'extrapolated': not inside})
        return candidates[0] if len(candidates) == 1 else None

    def report(self):
        return {'segments': self.groups, 'jumps': self.jumps,
                'invalid_anchors': self.invalid, 'jump_detection_threshold_us': self.jump_us,
                'interpolation': 'linear within segments; <=2s extrapolation only at overall boundaries',
                'bound_meaning': 'conditional host-call half width; excludes transport and sensor latency'}


def affine_fit(points):
    """Fit centered coordinates; caller supplies bounded deltas, not epoch ns."""
    if len(points) < 2:
        return None
    mx, my = st.mean(p[0] for p in points), st.mean(p[1] for p in points)
    den = sum((x-mx)**2 for x, _ in points)
    if den == 0:
        return None
    slope = sum((x-mx)*(y-my) for x, y in points)/den
    return slope, my-slope*mx


def relative_fit(pairs):
    """Robust shared source→receipt estimate, NOT acquisition-time calibration.

    Theil-Sen relative rate, 10s-bin lowest-delay envelope, then robust affine
    fit. Unobservable constant minimum transmission delay remains in intercept.
    """
    pairs = sorted(set(pairs))
    if len(pairs) < 3:
        return None
    x0, y0 = pairs[0]
    p = [((x-x0)/1000, (y-y0)/1000) for x, y in pairs]
    subset = p[::max(1, len(p)//80)]
    slopes = [(b[1]-a[1])/(b[0]-a[0]) for i,a in enumerate(subset)
              for b in subset[i+1:] if b[0]-a[0] >= 1e6]
    if not slopes:
        return None
    slope = st.median(slopes)
    bins = defaultdict(list)
    for x,y in p:
        bins[int(x//10_000_000)].append((x,y))
    envelope = [min(v, key=lambda z: z[1]-slope*z[0]) for v in bins.values()]
    if len(envelope) >= 3:
        s = [(b[1]-a[1])/(b[0]-a[0]) for i,a in enumerate(envelope)
             for b in envelope[i+1:] if b[0]>a[0]]
        slope = st.median(s)
    intercept = quantile([y-slope*x for x,y in p], .01)
    residuals = [y-slope*x-intercept for x,y in p]
    return {'source_origin_ns': x0, 'host_origin_ns': y0,
            'slope': slope, 'intercept_us': intercept,
            'relative_drift_ppm': (slope-1)*1e6, 'batch_count': len(p),
            'source_span_s': (pairs[-1][0]-x0)/1e9,
            'receipt_residual_us_not_accuracy': stats(residuals),
            'method': 'shared_Polar_lower_envelope_relative_estimate',
            'transport_latency_us': None, 'hardware_validated': False}


def fitted_host(model, source_ns):
    # Preserve source_origin_ns as an integer before any float arithmetic.
    return model['host_origin_ns'] + round(1000*(model['intercept_us'] +
           model['slope']*((source_ns-model['source_origin_ns'])/1000)))


def load_markers(path):
    groups = defaultdict(list)
    for r in read_csv(path) if path else []:
        role = r['role']
        if role not in ('train','validate'):
            raise ValueError('Marker role must be train or validate')
        groups[(r['stream'], r['segment'])].append({**r,
            'x': int(r['source_time_us']), 'y': int(r['reference_elapsed_us'])})
    models = {}
    for key, rows in groups.items():
        train = [r for r in rows if r['role']=='train']
        if len({r['event_id'] for r in train}) != len(train):
            raise ValueError(f'Duplicate training event_id for {key}')
        train_ids = {r['event_id'] for r in train}
        if any(r['event_id'] in train_ids for r in rows if r['role']=='validate'):
            raise ValueError(f'Training and validation event_ids overlap for {key}')
        x0 = train[0]['x'] if train else 0
        fit = affine_fit([(r['x']-x0,r['y']) for r in train])
        if fit is None:
            models[key] = {'status':'insufficient_training_references', 'hardware_validated':False}
            continue
        slope, intercept = fit
        models[key] = {'status':'physical_reference_affine_estimate', 'source_origin_us':x0,
                       'slope':slope, 'intercept_us':intercept, 'hardware_validated':False,
                       'train_residual_us':stats(r['y']-(intercept+slope*(r['x']-x0)) for r in train),
                       'validation_residual_us':stats(r['y']-(intercept+slope*(r['x']-x0)) for r in rows if r['role']=='validate'),
                       'assumptions':'Operator-provided corresponding physical events; validation is independent only if event labels are independent.'}
    return models


def calibrate(models, stream, segment, source_us):
    m = models.get((stream,str(segment)))
    if not m or m.get('status') != 'physical_reference_affine_estimate':
        return None
    return m['intercept_us']+m['slope']*(source_us-m['source_origin_us'])


def align_polar(source, out, host, markers):
    streams = {s:read_csv(source/f'polar_{s}.csv') for s in ('ecg','acc')}
    groups = defaultdict(list)
    # ECG/ACC share the same physical device clock within a connection. Separate
    # regressions partition each source stream; normal recordings use subsegment 0.
    for stream, rows in streams.items():
        last = {}; sub = defaultdict(int)
        for r in rows:
            seg = int(r['connection_segment'])
            t = int(r['device_timestamp_ns'])
            if seg in last and t < last[seg]:
                sub[seg] += 1
            last[seg] = t
            receipt = host.map(int(r['host_monotonic_ns']))
            key = (seg,sub[seg],receipt['host_segment'] if receipt else 0)
            r['_key'] = key
            r['_stream'] = stream
            groups[key].append(r)
    models = {}
    summaries = []
    for key, rows in groups.items():
        batches = {}
        for r in rows:
            b = (r['_stream'],r['batch_index'])
            t, h = int(r['device_timestamp_ns']), int(r['host_monotonic_ns'])
            if b not in batches or t > batches[b][0]:
                batches[b] = (t,h)
        model = relative_fit(list(batches.values())) if key[2] else None
        models[key] = model
        summaries.append({'connection_segment':key[0], 'source_subsegment':key[1],
                          'host_segment':key[2], 'rows':len(rows),
                          'status':'relative_estimate' if model else 'unmapped',
                          'fit':model})
    for stream, rows in streams.items():
        if not rows: continue
        fields = [k for k in rows[0] if not k.startswith('_')]+[
            'source_subsegment','host_clock_segment','batch_receipt_elapsed_us',
            'native_receipt_elapsed_us','derived_elapsed_us','calibrated_elapsed_us',
            'mapping_method','host_anchor_bound_us','hardware_validated']
        def output():
            for r in rows:
                key = r['_key']; model = models[key]
                receipt = host.map(int(r['host_monotonic_ns']))
                mapped = host.map(fitted_host(model,int(r['device_timestamp_ns']))) if model else None
                if mapped and mapped['host_segment'] != key[2]: mapped = None
                # ns→us integer quotient preserves epoch precision; fractional remainder
                # is applied only after subtracting the marker origin.
                t = int(r['device_timestamp_ns'])
                cal = calibrate(markers,'polar_'+stream,key[0],t//1000)
                marker = markers.get(('polar_'+stream,str(key[0])))
                if cal is not None: cal += marker['slope']*(t%1000)/1000
                yield {**r,'source_subsegment':key[1], 'host_clock_segment':key[2],
                    'batch_receipt_elapsed_us':r['elapsed_us'],
                    'native_receipt_elapsed_us':rounded(receipt['elapsed_us'] if receipt else None),
                    'derived_elapsed_us':rounded(mapped['elapsed_us'] if mapped else None),
                    'calibrated_elapsed_us':rounded(cal),
                    'mapping_method':'relative_unknown_transport_latency' if mapped else 'unmapped',
                    'host_anchor_bound_us':rounded(mapped['anchor_bound_us'] if mapped else None),
                    'hardware_validated':False}
        write_csv(out/f'polar_{stream}_aligned.csv',fields,output())
    return summaries


def align_observations(rows, out, host, markers):
    belt=[]; hr=[]; sensors=[]; measurements=defaultdict(list); segments={}
    for r in rows:
        event = r['event']; d = payload(r)
        if event=='wearable_clock_segment':
            segments[r['device']] = d['connection_segment']
        if event=='wearable_time_measurement' and d.get('success') and d.get('mode')=='measure_only' and not d.get('offset_applied'):
            selected = next((s for s in d.get('samples',[]) if s.get('sequence')==d.get('selected_sequence')),None)
            if selected and abs(selected.get('phone_wall_clock_change_us',0))<=5000:
                measurements[(r['device'],str(d['connection_segment']))].append((int(r['elapsed_us']),selected))
        if event=='elastech_frame': belt.append(r)
        if event=='polar_sdk_hr': hr.append(r)
        if event=='sensor_sample':
            sensors.append({**r,'_segment':r.get('connection_segment') or str(segments.get(r['device'],1))})
    receipt_fields=['elapsed_us','host_utc_us','device','stretch_raw','rate_field_raw','frame_hex','heart_rate_bpm','rr_intervals_ms','values_json',
                    'derived_elapsed_us','calibrated_elapsed_us','mapping_method','calibration_method','hardware_validated']
    for name, data in [('elastech',belt),('polar_hr',hr)]:
        if data:
            def receipt_rows():
                for r in data:
                    segment=r.get('connection_segment') or '1'
                    cal=calibrate(markers,name,segment,int(r['elapsed_us']))
                    yield {**r,'derived_elapsed_us':r['elapsed_us'],
                        'calibrated_elapsed_us':rounded(cal),
                        'mapping_method':'receipt_only_no_sample_timestamp',
                        'calibration_method':'empirical_receipt_reference_mapping_not_sample_timestamp' if cal is not None else '',
                        'hardware_validated':False}
            write_csv(out/f'{name}_aligned.csv',receipt_fields,receipt_rows())
    count=defaultdict(int)
    fields=[k for k in sensors[0] if not k.startswith('_')] if sensors else []
    fields += ['source_time_us','source_connection_segment','derived_elapsed_us','calibrated_elapsed_us','mapping_method','host_anchor_bound_us','hardware_validated']
    def sensor_output():
        for r in sensors:
            exponent = int(r['timestamp_exponent'])+6
            t = int(r['device_timestamp'])
            source_us = t*10**exponent if exponent>=0 else t//10**(-exponent)
            seq=measurements[(r['device'],r['_segment'])]
            candidates=[]
            for observed,s in seq:
                t2,t3=int(s['t2_device_us']),int(s['t3_device_us'])
                if int(s.get('transport_round_trip_us',0))<0: continue
                # Absolute source timestamp stays integer; four-timestamp offset is
                # computed via differences, never double epoch ns.
                offset=((int(s['t1_phone_unix_us'])-t2)+(int(s['t4_phone_unix_us'])-t3))/2
                candidates.append(((t2+t3)//2,offset,observed))
            candidates.sort()
            mapped=None
            if candidates:
                x,off,hint=min(candidates,key=lambda p:abs(p[0]-source_us))
                if abs(x-source_us)<=60_000_000:
                    i=bisect.bisect_right([p[0] for p in candidates],source_us)
                    if 0<i<len(candidates):
                        a,b=candidates[i-1:i+1]
                        # Only interpolate offsets if both probes map to same wall
                        # clock segment. Never bridge a clock correction.
                        ma=host.map(a[0]*1000+round(a[1]*1000),'u',a[2])
                        mb=host.map(b[0]*1000+round(b[1]*1000),'u',b[2])
                        if ma and mb and ma['host_segment']==mb['host_segment'] and b[0]!=a[0]:
                            f=(source_us-a[0])/(b[0]-a[0]);off=a[1]+f*(b[1]-a[1])
                    unix_ns=source_us*1000+round(off*1000)
                    mapped=host.map(unix_ns,'u',int(r['elapsed_us']))
            method='four_timestamp_offset_estimate' if mapped else 'unmapped_no_valid_probe'
            count[method]+=1
            cal=calibrate(markers,'wearable:'+r['device'],r['_segment'],source_us)
            yield {**r,'source_time_us':source_us,'source_connection_segment':r['_segment'],
                   'derived_elapsed_us':rounded(mapped['elapsed_us'] if mapped else None),
                   'calibrated_elapsed_us':rounded(cal),'mapping_method':method,
                   'host_anchor_bound_us':rounded(mapped['anchor_bound_us'] if mapped else None),'hardware_validated':False}
    if sensors: write_csv(out/'wearable_aligned.csv',fields,sensor_output())
    return {'elastech':{'rows':len(belt),'method':'receipt_only','hardware_sequence_available':False},
            'polar_hr':{'rows':len(hr),'method':'receipt_only; RR is duration, not absolute beat time'},
            'wearables':{'rows':len(sensors),'mapped_counts':dict(count),'probe_groups':len(measurements)}}


def map_audio_frame(intervals, frame, host):
    """Query one file-frame coordinate; fail closed outside unambiguous intervals."""
    candidates=[]
    for interval in intervals:
        if not interval['first_frame']<=frame<=interval['last_frame']: continue
        h=interval['host_origin_ns']+round(1000*(interval['intercept_us']+interval['us_per_frame']*(frame-interval['frame_origin'])))
        mapped=host.map(h)
        if mapped and mapped['host_segment']==interval['host_segment']:
            candidates.append(mapped)
    return candidates[0] if len(candidates)==1 else None


def align_audio(rows, source, out, host, markers, export_audio_frames=False):
    groups=defaultdict(list)
    for r in rows:
        if r['event'].startswith('audio_'):
            d=payload(r)
            if 'record_id' in d and 'segment' in d:
                groups[(str(d['record_id']),str(d['segment']))].append(d)
    summaries=[]
    for (rid,seg),events in groups.items():
        invalidated=any(e.get('invalidates_segment') is True for e in events)
        write_errors=[str(e['write_error']) for e in events if e.get('write_error')]
        valid=[]
        for e in events:
            if not invalidated and e.get('event')=='audio_timestamp_anchor' and e.get('mapping_status')=='anchored_assuming_no_overrun' and e.get('file_frame_position') is not None:
                f,h=int(e['file_frame_position']),int(e['host_monotonic_ns'])
                m=host.map(h)
                if m: valid.append((f,h,m['host_segment']))
        # Split frame/time regressions and host discontinuities rather than fit
        # across them. No extrapolation beyond successfully committed anchors.
        runs=[]
        for a in valid:
            if not runs or a[0]<=runs[-1][-1][0] or a[1]<=runs[-1][-1][1] or a[2]!=runs[-1][-1][2]: runs.append([])
            runs[-1].append(a)
        intervals=[]
        for run in runs:
            if len(run)<2: continue
            f0,h0,_=run[0]
            fit=affine_fit([(f-f0,(h-h0)/1000) for f,h,_ in run])
            if fit is None: continue
            slope,intercept=fit
            residual=[(h-h0)/1000-(intercept+slope*(f-f0)) for f,h,_ in run]
            intervals.append({'first_frame':run[0][0],'last_frame':run[-1][0],
                'frame_origin':f0,'host_origin_ns':h0,'us_per_frame':slope,'intercept_us':intercept,
                'host_segment':run[0][2],'residual_us_not_accuracy':stats(residual)})
        path=next((e['recording_path'] for e in events if e.get('recording_path')),None)
        total=max((int(e.get('total_file_frames') or e.get('file_frames_written') or 0) for e in events),default=0)
        safe=''.join(c if c.isalnum() or c in '-_' else '_' for c in rid+'_'+seg)+'_'+hashlib.sha256((rid+'|'+seg).encode()).hexdigest()[:8]
        def frame_rows():
            for interval in intervals:
                for frame in range(interval['first_frame'],interval['last_frame']+1):
                    mapped=map_audio_frame(intervals,frame,host)
                    if not mapped: continue
                    rate=next((int(e['sample_rate_hz']) for e in events if e.get('sample_rate_hz')),0)
                    cal=calibrate(markers,'audio:'+rid,seg,frame*1_000_000//rate) if rate else None
                    yield {'record_id':rid,'segment':seg,'recording_path':path,'file_frame':frame,
                        'derived_elapsed_us':rounded(mapped['elapsed_us']),'calibrated_elapsed_us':rounded(cal),
                        'mapping_method':'android_frame_timestamp_assuming_no_overrun',
                        'hardware_validated':False}
        if intervals:
            write_csv(out/f'audio_{safe}_intervals.csv',
                ['first_frame','last_frame','frame_origin','host_origin_ns','us_per_frame','intercept_us','host_segment'],intervals)
        if intervals and export_audio_frames: write_csv(out/f'audio_{safe}_frames_aligned.csv',
            ['record_id','segment','recording_path','file_frame','derived_elapsed_us','calibrated_elapsed_us','mapping_method','hardware_validated'],frame_rows())
        summaries.append({'record_id':rid,'segment':seg,'recording_path':path,'written_frames_seen':total,
            'intervals':intervals,'status':'invalidated' if invalidated else 'conditional_frame_mapping' if intervals else 'unanchored',
            'invalidates_segment':invalidated,'write_errors':write_errors,
            'file_completeness':'unknown_write_error' if write_errors else 'not_independently_verified',
            'export':'all_anchored_frames' if export_audio_frames else 'compact_intervals',
            'formula':'host_ns = host_origin_ns + round(1000 * (intercept_us + us_per_frame * (frame - frame_origin))); then use the matching host-clock segment',
            'unmapped_frames':'All frames outside reported intervals are unanchored; no start-time substitute',
            'continuity_verified':False,'physical_input_latency_us':None})
    return summaries


def align_session(source, output, marker_path=None, export_audio_frames=False):
    source=Path(source).resolve();output=Path(output).resolve()
    if output==source or source in output.parents:
        raise ValueError('Output must be outside the immutable source session directory')
    if output.exists() and any(output.iterdir()):
        raise ValueError('Output directory must be new or empty; existing results are never overwritten')
    observations=read_csv(source/'research_observations.csv')
    manifest=json.loads((source/'session.json').read_text())
    markers=load_markers(Path(marker_path) if marker_path else None)
    output.mkdir(parents=True,exist_ok=True)
    host=HostClock(observations)
    report={'tool_version':1,'session_id':manifest.get('session_id'),'schema_version':manifest.get('schema_version'),
        'source_directory':str(source),'hardware_validated':False,'cross_device_accuracy_us':None,
        'host_clock':host.report(),'polar':align_polar(source,output,host,markers),
        'observations':align_observations(observations,output,host,markers),
        'audio':align_audio(observations,source,output,host,markers,export_audio_frames),
        'physical_reference_models':{f'{k[0]}|{k[1]}':v for k,v in markers.items()},
        'limits':['Matching time labels is not hardware synchronous sampling.',
          'Polar relative offset includes unknown minimum transport latency; relative drift can include changing latency.',
          'ElasTech has receipt timestamps only; optional physical-reference markers map its receipt coordinate empirically and cannot recover hardware sample timestamps or packet sequence.',
          'Host interpolation bounds do not include transport, firmware timestamps, route or transducer delay.',
          'OpenEarable mapping uses measure_only probes exclusively; offset_write measurements are not applied twice.',
          'Audio outside valid anchored frame intervals is unanchored; no WAV filename/start-time inference.',
          'Physical markers require distinct train/validate event IDs; fit residuals do not automatically validate hardware.']}
    report['source_files']=[{'file':p.name,'sha256':hashlib.sha256(p.read_bytes()).hexdigest(),'bytes':p.stat().st_size}
                            for p in sorted(source.iterdir()) if p.is_file() and p.suffix in ('.csv','.json')]
    (output/'alignment.json').write_text(json.dumps(report,indent=2,ensure_ascii=False)+'\n')
    lines=['# Derived clock alignment — unvalidated','',f'Session: {report["session_id"]}',
           f'Original schema: {report["schema_version"]}. Source files are unchanged; hashes are in alignment.json.',
           '', '## What the derived columns mean','',
           '`derived_elapsed_us` is a model estimate on the session receipt clock. '
           '`elapsed_us` / `batch_receipt_elapsed_us` remain original receipt times. '
           '`calibrated_elapsed_us` exists only where explicit physical-reference training data were supplied.',
           '', '## Limitations and missing validation','']+['- '+s for s in report['limits']]
    lines += ['',f'Host anchors: {sum(len(g) for g in host.groups)}; segments: {len(host.groups)}; detected jumps: {len(host.jumps)}.',
              f'Polar fit groups: {len(report["polar"])}. Audio groups: {len(report["audio"])}.',
              '', '## Physical-reference CSV','',
              '`stream,segment,source_time_us,reference_elapsed_us,event_id,role`', '',
              'Stream keys: `polar_ecg`, `polar_acc`, `elastech`, `polar_hr`, `wearable:<device ID>`, `audio:<record ID>`. '
              'Polar source_time_us is the integer ns timestamp divided by 1000; OE uses its source timestamp converted to us; '
              'audio uses file_frame / sample_rate in us; ElasTech and Polar HR use receipt elapsed_us. Segment is the exported connection/recording segment (ElasTech defaults to 1). '
              'Use at least two distinct train events and separate validate events. Report held-out residuals and physical event uncertainty.',
              '', 'ElasTech calibration is only an empirical mapping of corresponding events on its receipt timeline, not a recovered hardware sample clock.',
              '', 'Audio defaults to compact interval formulas. Query any frame using map_audio_frame(intervals, frame, host). '
              'Use --audio-frames only when a potentially large CSV containing every anchored frame is required. '
              'An invalidates_segment event discards the whole segment mapping, including earlier anchors.']
    (output/'alignment.md').write_text('\n'.join(lines)+'\n')
    return report


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('session',type=Path)
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--markers',type=Path)
    parser.add_argument('--audio-frames',action='store_true',help='Explicitly export every anchored audio frame; default is compact interval formulas')
    args=parser.parse_args()
    report=align_session(args.session,args.output,args.markers,args.audio_frames)
    print(json.dumps({'output':str(args.output),'polar_groups':len(report['polar']),
                      'hardware_validated':False,'cross_device_accuracy_us':None}))
