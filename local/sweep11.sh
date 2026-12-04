#!/usr/bin/env bash
# Ceiling run: sweep9's stacks (same images, pools, pinning, nginx edge), but the load generator is
# vegeta instead of k6, because k6 tops out around 3,500 RPS on its 2 cores.
# vegeta replays the same request mix from a fixed target list (50% latest feed / 20% page 2 /
# 10% page 1 / 20% chirp detail, detail IDs picked the way k6/benchmark.js picks them), at a constant
# rate, with a 5 s timeout and at most 1,500 requests in flight (k6's VU cap).
# Core layout: vegeta + sampler cpus 0-1, MySQL + nginx edge cpu 2, app cpu 3 (--cpus 1).
# LAYOUT=split: vegeta + sampler cpu 0, nginx edge cpu 1, MySQL cpu 2, app cpu 3, so neither the edge nor
#   MySQL shares a core (at 3,000 RPS they used 55% of cpu 2 together, and vegeta 24% of one core).
# Usage: TESTS="rust:3000 go:3000 adonis:3000 rust:3500 ..." local/sweep11.sh [duration]
#   COOLDOWN=0 starts each test right after the previous one (a warm step up instead of a cold start).
#   STOP_AFTER_FAIL=1 skips the remaining rust levels once rust has failed twice in a row.
set -uo pipefail
duration=${1:-60s}
here=$(cd "$(dirname "$0")" && pwd)
out="$here/results/sweep-${TAG:-ceiling}-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$out"; : > "$out/targets"; : > "$out/tests.jsonl"
pw=bench
apps=(laravel-rust laravel-go adonis-kysely)
short() { case $1 in laravel-rust) echo rust;; laravel-go) echo go;; adonis-kysely) echo adonis;; esac; }
long() { case $1 in rust) echo laravel-rust;; go) echo laravel-go;; adonis) echo adonis-kysely;; esac; }
log() { echo "[$(date +%T)] $*" | tee -a "$out/progress.log"; }
laravel_key="base64:$(openssl rand -base64 32)"; adonis_key=$(openssl rand -hex 16)
vegeta=${VEGETA:-$here/bin/vegeta}
if [ "${LAYOUT:-shared}" = split ]; then edge_cpus=1 gen_cpus=0; else edge_cpus=2 gen_cpus=0-1; fi

env_for() {  # same settings as sweep9 (Go with interpolateParams, pool 20 everywhere)
  case $1 in
    laravel-rust) ENVS=(-e APP_ENV=production -e APP_DEBUG=false -e "APP_KEY=$laravel_key" -e APP_URL=http://edge
      -e DB_CONNECTION=mysql -e "DATABASE_URL=mysql://root:$pw@mysql:3306/chirper" -e DB_MAX_CONNECTIONS=20
      -e LOG_CHANNEL=stderr -e LOG_LEVEL=warning -e SERVER_HOST=0.0.0.0 -e PORT=8000) ;;
    laravel-go) ENVS=(-e APP_ENV=production -e APP_DEBUG=false -e "APP_KEY=$laravel_key" -e APP_URL=http://edge
      -e "DATABASE_URL=mysql://root:$pw@mysql:3306/chirper?interpolateParams=true" -e DB_MAX_CONNECTIONS=20
      -e LOG_CHANNEL=stderr -e LOG_LEVEL=warning -e SERVER_HOST=0.0.0.0 -e SERVER_PORT=8000) ;;
    adonis-kysely) ENVS=(-e NODE_ENV=production -e TZ=UTC -e HOST=0.0.0.0 -e PORT=8000 -e LOG_LEVEL=warn
      -e "APP_KEY=$adonis_key" -e APP_URL=http://edge -e SESSION_DRIVER=cookie -e DB_DATABASE=db.sqlite3
      -e MYSQL_HOST=mysql -e MYSQL_PORT=3306 -e MYSQL_USER=root -e "MYSQL_PASSWORD=$pw" -e MYSQL_DATABASE=chirper
      -e DB_MAX_CONNECTIONS=20) ;;
  esac
}

add_target() { echo "$1=$(docker inspect -f '{{.Id}}' "$2")" >> "$out/targets"; }
teardown() {
  docker rm -f vegeta sweep-sampler >/dev/null 2>&1
  for a in "${apps[@]}"; do s=$(short $a); docker rm -fv $s-app $s-edge $s-mysql >/dev/null 2>&1; done
}
teardown

i=0
for a in "${apps[@]}"; do
  s=$(short $a); net=bench-$s; i=$((i + 1))
  docker network inspect $net >/dev/null 2>&1 || docker network create $net >/dev/null
  env_for $a; envs=("${ENVS[@]}")
  initdb=(); [ $a = adonis-kysely ] && initdb=(-v "$here/docker/schema.sql:/docker-entrypoint-initdb.d/schema.sql:ro")
  sed "s#\${EDGE_NAME}#$s#" "$here/docker/edge-log.conf" > "$out/edge-$s.conf"
  log "starting $a stack"
  docker run -d --name $s-mysql --network $net --network-alias mysql --cpus 1 --cpuset-cpus 2 --memory 1536m \
    -e MYSQL_ROOT_PASSWORD=$pw -e MYSQL_DATABASE=chirper "${initdb[@]}" mysql:8.4 >/dev/null
  until docker exec $s-mysql mysql -uroot -p$pw -h127.0.0.1 -e 'select 1' >/dev/null 2>&1; do sleep 1; done
  case $a in
    laravel-rust) docker run --rm --network $net "${envs[@]}" bench/$a chirper-laravel-rust migrate --force > "$out/$s-migrate.log" 2>&1 ;;
    laravel-go) docker run --rm --network $net "${envs[@]}" bench/$a /app/app migrate --force > "$out/$s-migrate.log" 2>&1 ;;
  esac
  docker run -d --name $s-app --network $net --network-alias app --cpus 1 --cpuset-cpus 3 --memory 1g --ulimit nofile=65536:65536 "${envs[@]}" bench/$a >/dev/null
  docker run -d --name $s-edge --network $net --network-alias edge --cpuset-cpus $edge_cpus --memory 512m --ulimit nofile=65536:65536 -p 1808$i:80 \
    -v "$out/edge-$s.conf:/etc/nginx/nginx.conf:ro" -v "$out:/out" nginx:1.29-alpine >/dev/null
  for t in $(seq 60); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: edge' http://127.0.0.1:1808$i/up)" = 200 ] && break; sleep 1
  done
  curl -s -H 'Host: edge' 'http://127.0.0.1:1808'$i'/api/v1/chirps' > "$out/$s-page1.json"
  curl -s -H 'Host: edge' 'http://127.0.0.1:1808'$i'/api/v1/chirps?page=2' > "$out/$s-page2.json"
  # Target list: 1,000 requests in the k6 mix, shuffled with a fixed seed; vegeta cycles through it.
  python3 - "$out/$s-page1.json" "$out/$s-page2.json" > "$out/targets-$s.txt" <<'PY'
import json, random, sys
ids = [c['id'] for f in sys.argv[1:] for c in json.load(open(f))['data']]
assert len(ids) == 100, len(ids)
reqs = ['/api/v1/chirps'] * 500 + ['/api/v1/chirps?page=2'] * 200 + ['/api/v1/chirps?page=1'] * 100
for it in range(200):  # k6/benchmark.js detail(): 4 of 5 reads use the first 20 IDs
    pool = 20 if it % 5 < 4 else len(ids)
    reqs.append(f'/api/v1/chirps/{ids[(it // 5) % pool]}')
random.Random(2026).shuffle(reqs)
for r in reqs:
    print(f'GET http://edge{r}\nAccept: application/json\nAccept-Encoding: gzip\n')
PY
  log "$a ready: seed $(docker exec $s-mysql mysql -uroot -p$pw chirper -N -e 'select count(*) from authors; select count(*) from chirps' 2>/dev/null | tr '\n' ' ') page2=$(wc -c < "$out/$s-page2.json")B targets=$(grep -c ^GET "$out/targets-$s.txt")"
  for c in app mysql edge; do add_target $s-$c $s-$c; done
done

docker run -d --name sweep-sampler --cpuset-cpus 0 --cgroupns=host -v /sys/fs/cgroup:/host-cg:ro -v "$here/sampler3.py:/sampler.py:ro" \
  -v "$out:/map:ro" python:3.13-alpine python -u /sampler.py >/dev/null

run_vegeta() {  # short-app rate duration name
  local s=$1 rate=$2 dur=$3 name=$4
  docker run -d --name vegeta --network bench-$s --cpuset-cpus $gen_cpus --memory 2g --ulimit nofile=65536:65536 \
    -v "$vegeta:/vegeta:ro" -v "$out:/out" alpine:3.21 sh -c \
    "/vegeta attack -targets=/out/targets-$s.txt -rate=$rate/1s -duration=$dur -timeout=5s -workers=200 -max-workers=1500 \
       -keepalive=true -max-body=0 -name=$name > /out/$name.bin" >/dev/null
  echo "vegeta=$(docker inspect -f '{{.Id}}' vegeta)" >> "$out/targets"
  local t0; t0=$(python3 -c 'import time; print(time.time())')
  docker wait vegeta >/dev/null
  local t1; t1=$(python3 -c 'import time; print(time.time())')
  docker logs vegeta > "$out/$name.vegeta.log" 2>&1; docker rm vegeta >/dev/null
  sed -i '/^vegeta=/d' "$out/targets"
  "$vegeta" report -type=json "$out/$name.bin" > "$out/$name.json"
  gzip -f "$out/$name.bin"
  echo "{\"name\":\"$name\",\"app\":\"$(long $s)\",\"rate\":$rate,\"dur\":${dur%s},\"t0\":$t0,\"t1\":$t1}" >> "$out/tests.jsonl"
}

log "layout ${LAYOUT:-shared}: edge cpus $edge_cpus, vegeta cpus $gen_cpus"
log "warm-up: 20s at 500 RPS per app (not scored)"
for a in "${apps[@]}"; do s=$(short $a); run_vegeta $s 500 20s warmup-$s; sleep 10; done

fails=0
for t in ${TESTS:-rust:3000 go:3000 adonis:3000 rust:3500 rust:4000 rust:4500 rust:5000 rust:5500 rust:6000 rust:7000}; do
  s=${t%%:*} rate=${t##*:}
  if [ $s = rust ] && [ "${STOP_AFTER_FAIL:-1}" = 1 ] && [ $fails -ge 2 ]; then log "skip $t (rust failed twice)"; continue; fi
  log "test $s at $rate RPS"
  n=$(grep -c "\"name\":\"v$rate-$s[\"-]" "$out/tests.jsonl"); name="v$rate-$s"; [ "$n" -gt 0 ] && name="$name-r$((n + 1))"
  run_vegeta $s $rate $duration "$name"
  line=$(python3 "$here/ceiling_report.py" "$out" --last)
  echo "$line" | tee -a "$out/progress.log"
  if [ $s = rust ]; then case "$line" in *"| holds |"*) fails=0 ;; *) fails=$((fails + 1)) ;; esac; fi
  sleep ${COOLDOWN:-20}
done
docker logs sweep-sampler > "$out/resources.jsonl" 2>/dev/null
for a in "${apps[@]}"; do s=$(short $a); docker logs $s-app > "$out/$s-app.log" 2>&1; done
python3 "$here/ceiling_report.py" "$out" | tee "$out/report.txt"
teardown
log "sweep finished: $out"
