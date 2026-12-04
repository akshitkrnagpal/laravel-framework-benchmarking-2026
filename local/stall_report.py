"""Find app-side stalls in each test window from the nginx edge timing log.
The edge log has one line per request: "<epoch.msec> <status> <upstream_response_time> <request_time>".
upstream_response_time is how long the app took (excludes k6 and the network to k6).
Usage: python3 stall_report.py <sweep-dir>
"""
import json, sys
from collections import defaultdict
from pathlib import Path

out = Path(sys.argv[1])
SHORT = {'laravel-rust': 'rust', 'laravel-go': 'go', 'adonis-kysely': 'adonis'}
tests = [json.loads(l) for l in (out / 'tests.jsonl').read_text().splitlines()]
tests = [t for t in tests if not t['name'].startswith('warmup')]

logs = {}
def load(s):
    if s not in logs:
        rows = []
        for line in (out / f'edge-{s}.log').read_text().splitlines():
            p = line.split()
            if len(p) < 4 or p[2] == '-':
                continue
            rows.append((float(p[0]), max(float(x) for x in p[2].replace(':', ',').split(',') if x.strip() not in ('', '-')) * 1000))
        rows.sort()
        logs[s] = rows
    return logs[s]

print('| Test | Requests | App p99 ms | App max ms | > 50 ms | > 100 ms | Worst 1 s window (p99 / max ms) | Dropped |')
print('|---|---|---|---|---|---|---|---|')
for t in sorted(tests, key=lambda t: (t['rate'], t['app'], t.get('rep', 0))):
    s = SHORT[t['app']]
    rows = [r for r in load(s) if t['t0'] + 1 <= r[0] <= t['t1'] - 1]
    if not rows:
        continue
    lat = sorted(r[1] for r in rows)
    p99 = lat[int(len(lat) * 0.99)]
    sec = defaultdict(list)
    for ts, ms in rows:
        sec[int(ts)].append(ms)
    worst = max(sec, key=lambda k: max(sec[k]))
    w = sorted(sec[worst])
    summ = out / f"{t['name']}.json"
    drops = json.loads(summ.read_text())['metrics'].get('dropped_iterations', {}).get('values', {}).get('count', 0) if summ.exists() else '?'
    print(f"| {t['name']} | {len(rows)} | {p99:.1f} | {lat[-1]:.0f} | {sum(x > 50 for x in lat)} | {sum(x > 100 for x in lat)} "
          f"| +{worst - int(t['t0'])}s: {w[int(len(w) * 0.99)]:.0f} / {w[-1]:.0f} | {drops:.0f} |")
