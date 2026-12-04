"""Summarise one local run the way the benchmark README describes.

Ramp throughput: bucket phase=load points into non-overlapping 10 s windows from
start-utc.txt; among full windows with zero HTTP failures, take the one with the
most successful requests / 10. Report that window's drops and failed checks.

Usage: python3 analyze.py <run-dir> [<run-dir> ...]
Writes <run-dir>/analysis.json and prints a one-line summary per run.
"""
import gzip
import json
import math
import re
import sys
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

WINDOW = 10.0


def parse_utc(text):
    # macOS `date` has no %3N, so run.sh writes e.g. "13:13:56.3NZ"; keep whole seconds then.
    text = re.sub(r'\.\d*N', '', text.strip())
    return datetime.fromisoformat(text.replace('Z', '+00:00')).timestamp()


def k6_time(value):
    # "2026-12-03T13:20:01.123456789Z" (sometimes with an offset) -> epoch seconds.
    if value.endswith('Z'):
        value, tz = value[:-1], 0
    else:
        sign, off = value[-6], value[-5:]
        value = value[:-6]
        tz = (1 if sign == '+' else -1) * (int(off[:2]) * 3600 + int(off[3:]) * 60)
    date, _, rest = value.partition('T')
    clock, _, frac = rest.partition('.')
    hh, mm, ss = clock.split(':')
    y, mo, d = date.split('-')
    day = datetime(int(y), int(mo), int(d), tzinfo=timezone.utc).timestamp()
    return day + int(hh) * 3600 + int(mm) * 60 + int(ss) + (float('0.' + frac) if frac else 0.0) - tz


def percentile(sorted_values, p):
    if not sorted_values:
        return None
    pos = (len(sorted_values) - 1) * p / 100
    lo, hi = math.floor(pos), math.ceil(pos)
    return sorted_values[lo] + (sorted_values[hi] - sorted_values[lo]) * (pos - lo)


def analyze(run):
    run = Path(run)
    t0 = parse_utc((run / 'start-utc.txt').read_text())
    t1 = parse_utc((run / 'end-utc.txt').read_text())
    full_windows = int((t1 - t0) // WINDOW)

    ok = defaultdict(int)
    failed = defaultdict(int)
    durations = defaultdict(list)
    ok_durations = defaultdict(list)
    failed_checks = defaultdict(int)
    drops = defaultdict(float)
    status_counts = defaultdict(int)
    timeouts = 0

    wanted = ('"http_req_failed"', '"http_req_duration"', '"checks"', '"dropped_iterations"')
    with gzip.open(run / 'samples.json.gz', 'rt') as f:
        for line in f:
            if '"Point"' not in line or not any(w in line for w in wanted):
                continue
            point = json.loads(line)
            data = point['data']
            tags = data.get('tags') or {}
            w = int((k6_time(data['time']) - t0) // WINDOW)
            metric = point['metric']
            if metric == 'dropped_iterations':
                drops[w] += data['value']
                continue
            if tags.get('phase') != 'load':
                continue
            if metric == 'http_req_failed':
                if data['value']:
                    failed[w] += 1
                    status_counts[tags.get('status', '?')] += 1
                    if tags.get('error_code') == '1050':
                        timeouts += 1
                else:
                    ok[w] += 1
            elif metric == 'http_req_duration':
                durations[w].append(data['value'])
                if tags.get('expected_response') == 'true':
                    ok_durations[w].append(data['value'])
            elif metric == 'checks' and not data['value']:
                failed_checks[w] += 1

    candidates = [w for w in range(full_windows) if failed[w] == 0 and ok[w] > 0]
    best = max(candidates, key=lambda w: (ok[w], -w)) if candidates else None
    best_lat = sorted(durations[best]) if best is not None else []

    # Resources (cgroup counters sampled ~1/s from outside the containers).
    cpu = defaultdict(list)  # name -> [(t, pct of one core)]
    mem = defaultdict(list)
    prev = {}
    res_path = run / 'resources.jsonl'
    if res_path.exists():
        for line in res_path.read_text().splitlines():
            try:
                row = json.loads(line)
            except json.JSONDecodeError:
                continue
            t = row.pop('t')
            for name, v in row.items():
                if not v:
                    continue
                if name in prev:
                    pt, pu = prev[name]
                    if t > pt:
                        cpu[name].append((t, (v['cpu_usec'] - pu) / 1e6 / (t - pt) * 100))
                mem[name].append((t, v['mem'] / 2**20))
                prev[name] = (t, v['cpu_usec'])

    def in_run(series):
        return [(t, v) for t, v in series if t0 <= t <= t1]

    def rolling_max(series, seconds):
        pts = in_run(series)
        best_avg = 0.0
        for i in range(len(pts)):
            window = [v for t, v in pts[i:] if t - pts[i][0] < seconds]
            if len(window) >= seconds * 0.8:
                best_avg = max(best_avg, sum(window) / len(window))
        return best_avg

    def avg_between(series, a, b):
        vals = [v for t, v in series if a <= t < b]
        return sum(vals) / len(vals) if vals else None

    resources = {}
    for name in ('app', 'mysql', 'edge'):
        if not cpu[name]:
            continue
        resources[name] = {
            'cpu_peak_10s_avg_pct': round(rolling_max(cpu[name], 10), 1),
            'cpu_peak_60s_avg_pct': round(rolling_max(cpu[name], 60), 1),
            'cpu_best_window_pct': (round(avg_between(cpu[name], t0 + best * WINDOW, t0 + (best + 1) * WINDOW), 1)
                                    if best is not None else None),
            'cpu_last_60s_pct': round(avg_between(cpu[name], t1 - 70, t1 - 10) or 0, 1),
            'mem_peak_mib': round(max(v for _, v in in_run(mem[name])), 1),
        }

    total_ok = sum(ok.values())
    total_failed = sum(failed.values())
    result = {
        'run': run.name,
        'full_windows': full_windows,
        'best_window': None if best is None else {
            'start': f'{int(best * WINDOW // 60)}m{int(best * WINDOW % 60):02d}s',
            'successful_rps': ok[best] / WINDOW,
            'p50_ms': round(percentile(best_lat, 50), 1),
            'p95_ms': round(percentile(best_lat, 95), 1),
            'p99_ms': round(percentile(best_lat, 99), 1),
            'dropped_iterations': drops[best],
            'failed_checks': failed_checks[best],
        },
        'totals': {
            'successful_requests': total_ok,
            'failed_requests': total_failed,
            'timeouts_1050': timeouts,
            'failed_status_counts': dict(status_counts),
            'dropped_iterations': sum(drops.values()),
            'failed_checks': sum(failed_checks.values()),
        },
        'first_failure_window': (lambda ws: None if not ws else f'{int(min(ws) * WINDOW // 60)}m{int(min(ws) * WINDOW % 60):02d}s')(
            [w for w in failed if failed[w]]),
        'resources': resources,
        'series': {
            'window_s': WINDOW,
            'successful_rps': [ok[w] / WINDOW for w in range(full_windows)],
            'failed_rps': [failed[w] / WINDOW for w in range(full_windows)],
            'p50_ms_ok': [round(percentile(sorted(ok_durations[w]), 50) or 0, 1) for w in range(full_windows)],
            'app_cpu_pct': [round(avg_between(cpu['app'], t0 + w * WINDOW, t0 + (w + 1) * WINDOW) or 0, 1)
                            for w in range(full_windows)] if cpu['app'] else [],
        },
    }
    (run / 'analysis.json').write_text(json.dumps(result, indent=1))
    return result


if __name__ == '__main__':
    for arg in sys.argv[1:]:
        r = analyze(arg)
        b = r['best_window'] or {}
        app = r['resources'].get('app', {})
        print(f"{r['run']}: best {b.get('successful_rps')} RPS at {b.get('start')} "
              f"(p50 {b.get('p50_ms')} / p95 {b.get('p95_ms')} / p99 {b.get('p99_ms')} ms, "
              f"drops {b.get('dropped_iterations')}, failed checks {b.get('failed_checks')}); "
              f"app CPU peak10s {app.get('cpu_peak_10s_avg_pct')}% mem peak {app.get('mem_peak_mib')} MiB; "
              f"totals {r['totals']}")
