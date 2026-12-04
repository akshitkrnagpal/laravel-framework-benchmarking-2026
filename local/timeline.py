"""Per-second timeline of one or more tests: requests served per second, app latency (from the nginx edge
log's upstream_response_time) and app CPU (from the sampler).
Usage: python3 timeline.py <sweep-dir> <test-name> [<test-name> ...]
"""
import json, sys
from collections import defaultdict
from pathlib import Path

out = Path(sys.argv[1])
SHORT = {'laravel-rust': 'rust', 'laravel-go': 'go', 'adonis-kysely': 'adonis'}
tests = {t['name']: t for t in (json.loads(l) for l in (out / 'tests.jsonl').read_text().splitlines())}
res = [json.loads(l) for l in (out / 'resources.jsonl').read_text().splitlines() if l.startswith('{')]

def edge(s, t0, t1):
    sec = defaultdict(list)
    for line in (out / f'edge-{s}.log').read_text().splitlines():
        p = line.split()
        if len(p) < 4 or p[2] == '-':
            continue
        ts = float(p[0])
        if not t0 <= ts <= t1:
            continue
        try:
            up = max(float(x) for x in p[2].replace(':', ',').split(',') if x.strip() not in ('', '-'))
        except ValueError:
            continue
        sec[int(ts)].append(up * 1000)
    return sec

def cpu(name):
    c, prev = {}, None
    for r in res:
        if name in r:
            if prev:
                c[int(r['t'])] = (r[name]['cpu_usec'] - prev[1]) / 1e4 / (r['t'] - prev[0])
            prev = (r['t'], r[name]['cpu_usec'])
    return c

for name in sys.argv[2:]:
    t = tests[name]
    s = SHORT[t['app']]
    sec = edge(s, t['t0'], t['t1'])
    c = cpu(f'{s}-app')
    print(f'== {name}')
    for k in sorted(sec):
        v = sorted(sec[k])
        print(f"+{k - int(t['t0']):>2}s {len(v):>5}/s  p50 {v[len(v) // 2]:>6.1f} ms  max {v[-1]:>6.0f} ms  cpu {c.get(k, 0):>4.0f}%")
