#!/usr/bin/env bash
# Fixed-rate comparison of Laravel Rust, Laravel Go and AdonisJS + Kysely.
# All three stacks stay up (each: app 1 vCPU/4 GiB, MySQL 8.4 1 vCPU/4 GiB, nginx gzip edge 2 vCPU);
# only one is loaded at a time. Each level runs every app for DURATION at the same constant rate,
# rotating the order per level. k6 gets 4 vCPUs so the generator is never the limit.
# sweep3: every container pinned to its own VM vCPUs, so the app under test never shares a core:
#   app cpu 9 (+ --cpus 1), MySQL cpu 8, nginx edge cpus 6-7, k6 cpus 0-3, sampler cpu 4.
# sweep6: 4-vCPU instabox layout: app cpu 3 (--cpus 1), MySQL + nginx edge cpu 2, k6 cpus 0-1 (alone), sampler cpu 0.
# nginx gets nofile 65536 (Docker here defaults to 1024, which ran out at ~3000 RPS).
# sweep10: sweep9 with the upstream README's Laravel Go settings by default: DB pool 40 and a plain
# DATABASE_URL (GO_DSN_PARAMS="?interpolateParams=true" restores the earlier one-round-trip tweak).
# sweep9: sweep8 + EDGE_CONF picks the edge config (default docker/edge-log.conf), and a per-second
# /proc/<app pid>/net/snmp sampler logs the app's new TCP connections (PassiveOpens) to conns-<app>.log.
# sweep8: sweep7 + app containers get nofile 65536 (Go/Node raise their soft limit themselves; Laravel Rust stays at 1024).
# sweep7: like sweep6, but k6 runs fixed-ramp.js: WARM s ramp (20%->100%) then DURATION at RATE; only the load window is scored.
# Usage: local/sweep.sh "1000 1500 2000 ..." [duration]
set -uo pipefail
levels=$1 duration=${2:-60s}
here=$(cd "$(dirname "$0")" && pwd)
out="$here/results/sweep-${TAG:-x}-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$out"; : > "$out/targets"; : > "$out/tests.jsonl"
pw=bench
read -ra apps <<< "${APPS:-laravel-rust laravel-go adonis-kysely}"
reps=${REPEATS:-3}
short() { case $1 in laravel-rust) echo rust;; laravel-go) echo go;; adonis-kysely) echo adonis;; esac; }
log() { echo "[$(date +%T)] $*" | tee -a "$out/progress.log"; }
laravel_key="base64:$(openssl rand -base64 32)"; adonis_key=$(openssl rand -hex 16)

env_for() {  # sets ENVS for app $1
  case $1 in
    laravel-rust) ENVS=(-e APP_ENV=production -e APP_DEBUG=false -e "APP_KEY=$laravel_key" -e APP_URL=http://edge
      -e DB_CONNECTION=mysql -e "DATABASE_URL=mysql://root:$pw@mysql:3306/chirper" -e DB_MAX_CONNECTIONS=${RUST_POOL:-20}
      -e LOG_CHANNEL=stderr -e LOG_LEVEL=warning -e SERVER_HOST=0.0.0.0 -e PORT=8000) ;;
    # interpolateParams: one round trip per query, like the Rust (cached prepared statements)
    # and Adonis (client-side escaping) apps, instead of prepare+execute+close.
    laravel-go) ENVS=(-e APP_ENV=production -e APP_DEBUG=false -e "APP_KEY=$laravel_key" -e APP_URL=http://edge
      -e "DATABASE_URL=mysql://root:$pw@mysql:3306/chirper${GO_DSN_PARAMS:-}" -e DB_MAX_CONNECTIONS=${GO_POOL:-40}
      -e LOG_CHANNEL=stderr -e LOG_LEVEL=warning -e SERVER_HOST=0.0.0.0 -e SERVER_PORT=8000) ;;
    adonis-kysely) ENVS=(-e NODE_ENV=production -e TZ=UTC -e HOST=0.0.0.0 -e PORT=8000 -e LOG_LEVEL=warn
      -e "APP_KEY=$adonis_key" -e APP_URL=http://edge -e SESSION_DRIVER=cookie -e DB_DATABASE=db.sqlite3
      -e MYSQL_HOST=mysql -e MYSQL_PORT=3306 -e MYSQL_USER=root -e "MYSQL_PASSWORD=$pw" -e MYSQL_DATABASE=chirper
      -e DB_MAX_CONNECTIONS=${ADONIS_POOL:-20}) ;;
  esac
}

add_target() { echo "$1=$(docker inspect -f '{{.Id}}' "$2")" >> "$out/targets"; }

teardown() {
  docker rm -f k6 sweep-sampler >/dev/null 2>&1
  for a in "${apps[@]}"; do s=$(short $a); docker rm -fv $s-app $s-edge $s-mysql >/dev/null 2>&1; done
}
teardown

i=0
for a in "${apps[@]}"; do
  s=$(short $a); net=bench-$s; i=$((i + 1))
  docker network inspect $net >/dev/null 2>&1 || docker network create $net >/dev/null
  env_for $a; envs=("${ENVS[@]}")
  initdb=(); [ $a = adonis-kysely ] && initdb=(-v "$here/docker/schema.sql:/docker-entrypoint-initdb.d/schema.sql:ro")
  sed "s#\${EDGE_NAME}#$s#" "$here/${EDGE_CONF:-docker/edge-log.conf}" > "$out/edge-$s.conf"
  log "starting $a stack"
  docker run -d --name $s-mysql --network $net --network-alias mysql --cpus 1 --cpuset-cpus 2 --memory 1536m \
    -e MYSQL_ROOT_PASSWORD=$pw -e MYSQL_DATABASE=chirper "${initdb[@]}" mysql:8.4 >/dev/null
  until docker exec $s-mysql mysql -uroot -p$pw -h127.0.0.1 -e 'select 1' >/dev/null 2>&1; do sleep 1; done
  case $a in
    laravel-rust) docker run --rm --network $net "${envs[@]}" bench/$a chirper-laravel-rust migrate --force > "$out/$s-migrate.log" 2>&1 ;;
    laravel-go) docker run --rm --network $net "${envs[@]}" bench/$a /app/app migrate --force > "$out/$s-migrate.log" 2>&1 ;;
  esac
  docker run -d --name $s-app --network $net --network-alias app --cpus 1 --cpuset-cpus 3 --memory 1g --ulimit nofile=65536:65536 "${envs[@]}" bench/$a >/dev/null
  docker run -d --name $s-edge --network $net --network-alias edge --cpuset-cpus 2 --memory 512m --ulimit nofile=65536:65536 -p 1808$i:80 \
    -v "$out/edge-$s.conf:/etc/nginx/nginx.conf:ro" -v "$out:/out" nginx:1.29-alpine >/dev/null
  for t in $(seq 60); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: edge' http://127.0.0.1:1808$i/up)" = 200 ] && break; sleep 1
  done
  curl -s -H 'Host: edge' 'http://127.0.0.1:1808'$i'/api/v1/chirps?page=2' > "$out/$s-page2.json"
  curl -s -H 'Host: edge' http://127.0.0.1:1808$i/api/v1/chirps/7 > "$out/$s-show.json"
  log "$a pool=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' $s-app | grep DB_MAX_CONNECTIONS) ready: seed $(docker exec $s-mysql mysql -uroot -p$pw chirper -N -e 'select count(*) from authors; select count(*) from chirps' 2>/dev/null | tr '\n' ' ') page2=$(wc -c < "$out/$s-page2.json")B show=$(wc -c < "$out/$s-show.json")B"
  for c in app mysql edge; do add_target $s-$c $s-$c; done
done

for a in "${apps[@]}"; do s=$(short $a); pid=$(docker inspect -f "{{.State.Pid}}" $s-app)
  (while [ -d /proc/$pid ]; do echo "$(date +%s.%N) $(awk '/^Tcp:/{n++} /^Tcp:/ && n==2{print $6, $7, $10}' /proc/$pid/net/snmp)"; sleep 1; done > "$out/conns-$s.log") &
done
docker run -d --name sweep-sampler --cpuset-cpus 0 --cgroupns=host -v /sys/fs/cgroup:/host-cg:ro -v "$here/sampler3.py:/sampler.py:ro" \
  -v "$out:/map:ro" python:3.13-alpine python -u /sampler.py >/dev/null

run_k6() {  # app rate duration name
  local a=$1 rate=$2 dur=$3 name=$4 rep=${5:-0} s; s=$(short $1)
  docker run -d --name k6 --network bench-$s --cpuset-cpus 0-1 --memory 2g --ulimit nofile=65536:65536 -u root \
    -v "$here/fixed-ramp.js:/fixed.js:ro" -v "$out:/out" grafana/k6:2.3.0 run --quiet --no-color --log-output none \
    --include-system-env-vars=false --env BASE_URL=http://edge --env RATE=$rate --env DURATION=$dur --env WARM=${WARM:-15} --env NAME=$name \
    /fixed.js >/dev/null
  echo "k6=$(docker inspect -f '{{.Id}}' k6)" >> "$out/targets"
  local t0; t0=$(python3 -c 'import time; print(time.time())')
  docker wait k6 >/dev/null
  local t1; t1=$(python3 -c 'import time; print(time.time())')
  docker logs k6 > "$out/$name.k6.log" 2>&1; docker rm k6 >/dev/null
  sed -i '/^k6=/d' "$out/targets"
  echo "{\"name\":\"$name\",\"app\":\"$a\",\"rate\":$rate,\"dur\":${dur%s},\"rep\":$rep,\"warm\":${WARM:-15},\"t0\":$t0,\"t1\":$t1}" >> "$out/tests.jsonl"
}

log "warm-up: 20s at 500 RPS per app (not scored)"
for a in "${apps[@]}"; do WARM=0 run_k6 $a 500 20s warmup-$(short $a); sleep 10; done
for a in "${apps[@]}"; do
  s=$(short $a)
  log "$a mysql after warm-up: $(docker exec $s-mysql mysql -uroot -p$pw -N -e "SHOW GLOBAL STATUS WHERE Variable_name IN ('Questions','Com_select','Com_stmt_prepare','Com_stmt_execute')" 2>/dev/null | tr '\t\n' '= ')"
done

rot=0
for rep in $(seq $reps); do
  for rate in $levels; do
    order=("${apps[@]:$rot}" "${apps[@]:0:$rot}"); rot=$(( (rot + 1) % ${#apps[@]} ))
    log "repeat $rep level $rate RPS: order ${order[*]}"
    for a in "${order[@]}"; do
      run_k6 $a $rate $duration "w$rate-$(short $a)-n$rep" $rep
      sleep 20   # cool-down so the next app starts from idle
    done
    python3 "$here/sweep_report3.py" "$out" --level $rate --rep $rep | tee -a "$out/progress.log"
  done
done
docker logs sweep-sampler > "$out/resources.jsonl" 2>/dev/null
for a in "${apps[@]}"; do s=$(short $a); docker logs $s-app > "$out/$s-app.log" 2>&1; done
python3 "$here/sweep_report3.py" "$out" | tee "$out/report.txt"
teardown
log "sweep finished: $out"
