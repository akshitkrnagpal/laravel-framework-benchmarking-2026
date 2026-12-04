#!/usr/bin/env bash
# Health snapshot of whatever run is in progress.
cd "$(dirname "$0")"
echo "== $(date +%T)"
docker ps --format '{{.Names}} {{.Status}}' | grep -E '^(app|mysql|edge|k6|sampler) ' || echo "(no benchmark containers running)"
docker stats --no-stream --format '{{.Name}} cpu={{.CPUPerc}} mem={{.MemUsage}}' app mysql edge k6 2>/dev/null
run=$(ls -d results/*-ramp-* 2>/dev/null | awk -F- '{print $NF" "$0}' | sort | tail -1 | cut -d" " -f2)
if [ -n "$run" ]; then
  start=$(cat "$run/start-utc.txt" 2>/dev/null)
  echo "latest run: $run (k6 start $start)"
  ls -l "$run/samples.json.gz" 2>/dev/null | awk '{printf "samples.json.gz %.1f MB\n", $5/1048576}'
  [ -s "$run/end-utc.txt" ] && echo "finished at $(cat "$run/end-utc.txt")" && tail -5 "$run/summary.txt"
fi
echo "-- app log (errors, last 10 min):"
docker logs --since 10m app 2>&1 | grep -i -E 'error|panic|fatal|exception|refused|too many' | tail -5
echo "-- edge log (last 10 min, upstream problems):"
docker logs --since 10m edge 2>&1 | grep -v -E 'notice' | tail -3
