"""Report for sweep11 (vegeta) runs: one row per test.
A test holds with 0 errors, at least 99% of the offered rate served as 200s, and p99 under 250 ms.
CPU columns average the sampler's per-container usage over the test window, skipping the first and last 3 s.
Usage: python3 ceiling_report.py <sweep-dir> [--last]
"""
import json, sys
from pathlib import Path

out = Path(sys.argv[1])
tests = [json.loads(l) for l in (out / 'tests.jsonl').read_text().splitlines()]
tests = [t for t in tests if not t['name'].startswith('warmup')]
if '--last' in sys.argv:
    tests = tests[-1:]
SHORT = {'laravel-rust': 'rust', 'laravel-go': 'go', 'adonis-kysely': 'adonis'}

rows = []
res = out / 'resources.jsonl'
if not res.exists():
    import subprocess
    res_text = subprocess.run(['docker', 'logs', 'sweep-sampler'], capture_output=True, text=True).stdout
else:
    res_text = res.read_text()
for l in res_text.splitlines():
    try:
        rows.append(json.loads(l))
    except ValueError:
        pass

def cpu(name, t0, t1):
    pts = [(r['t'], r[name]['cpu_usec']) for r in rows if name in r and t0 <= r['t'] <= t1]
    if len(pts) < 2:
        return None
    return (pts[-1][1] - pts[0][1]) / 1e6 / (pts[-1][0] - pts[0][0]) * 100

def pct(v):
    return '–' if v is None else f'{v:.0f}%'

if '--last' not in sys.argv:
    print('| Test | Offered | Sent/s | OK/s | Errors | p50 ms | p99 ms | max ms | App CPU | Edge CPU | MySQL CPU | vegeta CPU | Verdict |')
    print('|---|---|---|---|---|---|---|---|---|---|---|---|---|')
for t in tests:
    r = json.loads((out / f"{t['name']}.json").read_text())
    s = SHORT[t['app']]
    total = r['requests']
    ok = r['status_codes'].get('200', 0)
    errors = total - ok
    dur_s = (r['duration'] + r['wait']) / 1e9
    ok_rate = ok / dur_s if dur_s else 0
    lat = r['latencies']
    p50, p99, mx = lat['50th'] / 1e6, lat['99th'] / 1e6, lat['max'] / 1e6
    w0, w1 = t['t0'] + 3, t['t1'] - 3
    holds = errors == 0 and ok_rate >= 0.99 * t['rate'] and p99 < 250
    print(f"| {t['name']} | {t['rate']} | {r['rate']:.0f} | {ok_rate:.0f} | {errors} | {p50:.1f} | {p99:.1f} | {mx:.0f} "
          f"| {pct(cpu(f'{s}-app', w0, w1))} | {pct(cpu(f'{s}-edge', w0, w1))} | {pct(cpu(f'{s}-mysql', w0, w1))} "
          f"| {pct(cpu('vegeta', w0, w1))} | {'holds' if holds else 'fails'} |")
