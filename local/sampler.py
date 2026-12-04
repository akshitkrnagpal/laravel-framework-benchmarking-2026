# Reads each container's cgroup v2 counters once per second from outside the container.
# Usage: python sampler.py name=id [name=id ...]  -> JSON lines on stdout.
import json, sys, time

targets = dict(arg.split('=', 1) for arg in sys.argv[1:])

def read(path):
    with open(path) as f:
        return f.read()

while True:
    now = time.time()
    row = {'t': now}
    for name, cid in targets.items():
        base = f'/host-cg/docker/{cid}'
        try:
            usage = int(next(l.split()[1] for l in read(f'{base}/cpu.stat').splitlines() if l.startswith('usage_usec')))
            current = int(read(f'{base}/memory.current'))
            inactive = int(next(l.split()[1] for l in read(f'{base}/memory.stat').splitlines() if l.startswith('inactive_file ')))
            row[name] = {'cpu_usec': usage, 'mem': current - inactive}
        except (OSError, StopIteration):
            row[name] = None
    print(json.dumps(row), flush=True)
    time.sleep(max(0.0, 1.0 - (time.time() - now)))
