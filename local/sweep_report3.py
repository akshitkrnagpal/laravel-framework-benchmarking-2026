"""Per-level comparison for a sweep directory.
Usage: python3 sweep_report.py <sweep-dir> [--level RATE]
"""
import json, subprocess, sys
from collections import defaultdict
from pathlib import Path

out = Path(sys.argv[1])
only = int(sys.argv[sys.argv.index('--level') + 1]) if '--level' in sys.argv else None
only_rep = int(sys.argv[sys.argv.index('--rep') + 1]) if '--rep' in sys.argv else None
APPS = ['laravel-rust', 'laravel-go', 'adonis-kysely']
LABEL = {'laravel-rust': 'Laravel Rust', 'laravel-go': 'Laravel Go', 'adonis-kysely': 'AdonisJS+Kysely'}
SHORT = {'laravel-rust': 'rust', 'laravel-go': 'go', 'adonis-kysely': 'adonis'}

res_file = out / 'resources.jsonl'
lines = res_file.read_text().splitlines() if res_file.exists() else subprocess.run(
    ['docker', 'logs', 'sweep-sampler'], capture_output=True, text=True).stdout.splitlines()
series = defaultdict(list)  # name -> [(t, cpu%, mem MiB)]
prev = {}
for line in lines:
    try:
        row = json.loads(line)
    except json.JSONDecodeError:
        continue
    t = row.pop('t')
    for name, v in row.items():
        if name in prev and t > prev[name][0] and v['cpu_usec'] >= prev[name][1]:
            series[name].append((t, (v['cpu_usec'] - prev[name][1]) / 1e6 / (t - prev[name][0]) * 100, v['mem'] / 2**20))
        prev[name] = (t, v['cpu_usec'])

def cpu(name, a, b):
    vals = [c for t, c, _ in series.get(name, []) if a <= t <= b]
    return sum(vals) / len(vals) if vals else float('nan')

def mem(name, a, b):
    vals = [m for t, _, m in series.get(name, []) if a <= t <= b]
    return max(vals) if vals else float('nan')

def metric(m, key, field, default=0):
    return (m.get(key) or {}).get('values', {}).get(field, default)

rows = []
for line in (out / 'tests.jsonl').read_text().splitlines():
    test = json.loads(line)
    if test['name'].startswith('warmup') or (only and test['rate'] != only) or (only_rep and test.get('rep') != only_rep):
        continue
    f = out / f"{test['name']}.json"
    if not f.exists():
        rows.append({**test, 'error': 'no k6 summary'}); continue
    m = json.loads(f.read_text())['metrics']
    reqs = metric(m, 'http_reqs{phase:load}', 'count')
    failed = metric(m, 'http_req_failed{phase:load}', 'passes')
    ok_lat = m.get('http_req_duration{phase:load,expected_response:true}', {}).get('values', {})
    dur = float(test.get('dur', 60))
    s = SHORT[test['app']]
    a, b = test['t0'] + test.get('warm', 0) + 3, test['t1'] - 3  # skip k6 start-up and graceful stop
    rows.append({
        **test,
        'ok_rps': (reqs - failed) / dur, 'failed': failed, 'err_pct': 100 * failed / reqs if reqs else 0,
        'dropped': metric(m, 'dropped_iterations{phase:load}', 'count', None) if 'dropped_iterations{phase:load}' in m else metric(m, 'dropped_iterations', 'count'),
        'checks_failed': metric(m, 'checks{phase:load}', 'fails'),
        'p50': ok_lat.get('p(50)'), 'p95': ok_lat.get('p(95)'), 'p99': ok_lat.get('p(99)'),
        'app_cpu': cpu(f'{s}-app', a, b), 'app_mem': mem(f'{s}-app', a, b),
        'db_cpu': cpu(f'{s}-mysql', a, b), 'edge_cpu': cpu(f'{s}-edge', a, b), 'k6_cpu': cpu('k6', a, b),
    })

def fmt(x, d=1):
    return '—' if x is None or x != x else f'{x:.{d}f}'

by_level = defaultdict(dict)
for r in rows:
    by_level[(r['rate'], r.get('rep', 0))][r['app']] = r
for key in sorted(by_level):
    rate = key[0]
    warm = next((r.get('warm', 0) for r in by_level[key].values()), 0)
    print(f"\n### {rate} RPS offered{' after a ' + str(warm) + ' s ramp' if warm else ' (cold start)'}, run {key[1]} (1 min each)")
    print('| App | Successful RPS | Errors | Dropped | p50 / p95 / p99 ms | App CPU | App mem | MySQL CPU | k6 CPU | Verdict |')
    print('|---|---|---|---|---|---|---|---|---|---|')
    for app in APPS:
        r = by_level[key].get(app)
        if not r:
            continue
        if 'error' in r:
            print(f"| {LABEL[app]} | {r['error']} |"); continue
        held = r['failed'] == 0 and r['dropped'] == 0 and r['checks_failed'] == 0 and r['ok_rps'] >= 0.99 * rate and (r['p99'] or 0) < 250
        verdict = 'holds' if held else ('degraded' if r['err_pct'] < 1 and r['ok_rps'] >= 0.95 * rate else 'overloaded')
        print(f"| {LABEL[app]} | {fmt(r['ok_rps'])} | {int(r['failed'])} ({fmt(r['err_pct'],2)}%) | {int(r['dropped'])} | "
              f"{fmt(r['p50'])} / {fmt(r['p95'])} / {fmt(r['p99'])} | {fmt(r['app_cpu'],0)}% | {fmt(r['app_mem'],0)} MiB | "
              f"{fmt(r['db_cpu'],0)}% | {fmt(r['k6_cpu'],0)}% | {verdict} |")
(out / 'rows.json').write_text(json.dumps(rows, indent=1))
