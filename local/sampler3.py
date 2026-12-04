# Like sampler.py, but re-reads /map/targets (name=id lines) every second so
# short-lived containers (each k6 run) are picked up.
import json, os, time

def read(path):
    with open(path) as f:
        return f.read()

while True:
    now = time.time()
    try:
        targets = dict(l.split('=', 1) for l in read('/map/targets').split() if '=' in l)
    except OSError:
        targets = {}
    row = {'t': now}
    for name, cid in targets.items():
        base = f'/host-cg/docker/{cid}' if os.path.isdir(f'/host-cg/docker/{cid}') else f'/host-cg/system.slice/docker-{cid}.scope'
        try:
            usage = int(next(l.split()[1] for l in read(f'{base}/cpu.stat').splitlines() if l.startswith('usage_usec')))
            current = int(read(f'{base}/memory.current'))
            inactive = int(next(l.split()[1] for l in read(f'{base}/memory.stat').splitlines() if l.startswith('inactive_file ')))
            row[name] = {'cpu_usec': usage, 'mem': current - inactive}
        except (OSError, StopIteration):
            pass
    print(json.dumps(row), flush=True)
    time.sleep(max(0.0, 1.0 - (time.time() - now)))
