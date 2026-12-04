"""For each test, find the second where app latency first jumps (p50 over 50 ms) and print the host's CPU
steal (vmstat 'st') around it. Usage: python3 tipping.py <sweep-dir> <vmstat-log>
vmstat must be run as `vmstat -n -t 1` (timestamped, UTC as printed by the box).
"""
import json, sys, time, calendar
from collections import defaultdict
from pathlib import Path

out, vm = Path(sys.argv[1]), Path(sys.argv[2])
SHORT = {'laravel-rust': 'rust', 'laravel-go': 'go', 'adonis-kysely': 'adonis'}
steal = {}
for line in vm.read_text().splitlines():
    p = line.split()
    if len(p) < 19 or not p[0].isdigit():
        continue
    ts = calendar.timegm(time.strptime(f'{p[-2]} {p[-1]}', '%Y-%m-%d %H:%M:%S'))
    steal[ts] = int(p[16])

tests = [json.loads(l) for l in (out / 'tests.jsonl').read_text().splitlines()]
for t in tests:
    if t['name'].startswith('warmup'):
        continue
    s = SHORT[t['app']]
    sec = defaultdict(list)
    for line in (out / f'edge-{s}.log').read_text().splitlines():
        p = line.split()
        if len(p) < 4 or p[2] == '-':
            continue
        ts = float(p[0])
        if t['t0'] <= ts <= t['t1']:
            try:
                sec[int(ts)].append(max(float(x) for x in p[2].replace(':', ',').split(',') if x.strip() not in ('', '-')) * 1000)
            except ValueError:
                pass
    tip = next((k for k in sorted(sec)[1:] if sorted(sec[k])[len(sec[k]) // 2] > 50), None)
    window = [steal.get(k, '?') for k in range(int(t['t0']), int(t['t1']))]
    num = [x for x in window if x != '?']
    around = [steal.get(k, '?') for k in range(tip - 5, tip + 2)] if tip else []
    print(f"{t['name']:<14} tipped at {('+%ds' % (tip - int(t['t0']))) if tip else 'never':>6} | steal over test avg "
          f"{(sum(num) / len(num)) if num else 0:.1f}% max {max(num) if num else '?'}% | steal -5s..+1s around tip: {around}")
