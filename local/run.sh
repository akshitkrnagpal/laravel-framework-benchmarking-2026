#!/usr/bin/env bash
# Local reproduction of laravel-framework-benchmarking-2026 with the published sizes:
#   app 1 vCPU / 4 GiB, MySQL 8.4 1 vCPU / 4 GiB (local Docker), k6 2 vCPU / 8 GiB,
#   plus a 2-vCPU nginx edge that adds gzip like Laravel Cloud's edge does.
# Usage: local/run.sh <laravel-php|laravel-rust|adonis-kysely|laravel-go> <ramp|steady>
set -euo pipefail
app=$1 profile=$2
here=$(cd "$(dirname "$0")" && pwd)
run="$here/results/$app-$profile-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$run"
net=bench
pw=bench

cleanup() { docker rm -f k6 edge app mysql sampler >/dev/null 2>&1 || true; }
cleanup
docker network inspect $net >/dev/null 2>&1 || docker network create $net >/dev/null

# Throwaway per-run secrets (never committed).
laravel_key="base64:$(openssl rand -base64 32)"
adonis_key=$(openssl rand -hex 16)

initdb=()
case $app in
  adonis-kysely) initdb=(-v "$here/docker/schema.sql:/docker-entrypoint-initdb.d/schema.sql:ro") ;;
esac

echo "[$(date +%T)] starting mysql"
docker run -d --name mysql --network $net --cpus 1 --memory 4g \
  -e MYSQL_ROOT_PASSWORD=$pw -e MYSQL_DATABASE=chirper "${initdb[@]}" mysql:8.4 >/dev/null
until docker exec mysql mysql -uroot -p$pw -h127.0.0.1 -e 'select 1' >/dev/null 2>&1; do sleep 1; done

env_args=()
case $app in
  laravel-rust)
    env_args=(-e APP_ENV=production -e APP_DEBUG=false -e APP_KEY="$laravel_key" -e APP_URL=http://edge
              -e DB_CONNECTION=mysql -e DATABASE_URL="mysql://root:$pw@mysql:3306/chirper"
              -e DB_MAX_CONNECTIONS=20 -e LOG_CHANNEL=stderr -e LOG_LEVEL=warning
              -e SERVER_HOST=0.0.0.0 -e PORT=8000)
    migrate=(chirper-laravel-rust migrate --force) ;;
  laravel-php)
    env_args=(-e APP_ENV=production -e APP_DEBUG=false -e APP_KEY="$laravel_key" -e APP_URL=http://edge
              -e DB_CONNECTION=mysql -e DB_HOST=mysql -e DB_PORT=3306 -e DB_DATABASE=chirper
              -e DB_USERNAME=root -e DB_PASSWORD=$pw -e LOG_CHANNEL=stderr -e LOG_LEVEL=warning
              -e OCTANE_SERVER=frankenphp -e OCTANE_WORKERS=4 -e BENCHMARK_CPU_PROFILE=false)
    migrate=(php artisan migrate --force) ;;
  adonis-kysely)
    env_args=(-e NODE_ENV=production -e TZ=UTC -e HOST=0.0.0.0 -e PORT=8000 -e LOG_LEVEL=warn
              -e APP_KEY="$adonis_key" -e APP_URL=http://edge -e SESSION_DRIVER=cookie -e DB_DATABASE=db.sqlite3
              -e MYSQL_HOST=mysql -e MYSQL_PORT=3306 -e MYSQL_USER=root -e MYSQL_PASSWORD=$pw
              -e MYSQL_DATABASE=chirper -e DB_MAX_CONNECTIONS=20)
    migrate=() ;;
  laravel-go)
    env_args=(-e APP_ENV=production -e APP_DEBUG=false -e APP_KEY="$laravel_key" -e APP_URL=http://edge
              -e DATABASE_URL="mysql://root:$pw@mysql:3306/chirper" -e DB_MAX_CONNECTIONS=20
              -e LOG_CHANNEL=stderr -e LOG_LEVEL=warning -e SERVER_HOST=0.0.0.0 -e SERVER_PORT=8000)
    migrate=(/app/app migrate --force) ;;
  *) echo "unknown app $app" >&2; exit 2 ;;
esac

if [ ${#migrate[@]} -gt 0 ]; then
  echo "[$(date +%T)] migrating + seeding"
  docker run --rm --network $net "${env_args[@]}" bench/$app "${migrate[@]}" > "$run/migrate.log" 2>&1
fi
docker exec mysql mysql -uroot -p$pw chirper -N -e 'select (select count(*) from authors), (select count(*) from chirps)' 2>/dev/null | tee "$run/seed-counts.txt"

echo "[$(date +%T)] starting app + edge"
docker run -d --name app --network $net --cpus 1 --memory 4g "${env_args[@]}" bench/$app >/dev/null
docker run -d --name edge --network $net --cpus 2 --memory 1g -p 18080:80 \
  -v "$here/docker/edge.conf:/etc/nginx/nginx.conf:ro" nginx:1.29-alpine >/dev/null
for i in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: edge' http://127.0.0.1:18080/up || true)
  [ "$code" = 200 ] && break; sleep 1
done
[ "$code" = 200 ] || { echo "app never became healthy"; docker logs app | tail -30; cleanup; exit 1; }
curl -s -D "$run/preflight-headers.txt" -o /dev/null --compressed -H 'Host: edge' -H 'Accept: application/json' \
  -H 'Accept-Encoding: gzip' http://127.0.0.1:18080/api/v1/chirps
cat "$run/preflight-headers.txt"
if [ "${SMOKE:-}" = 1 ]; then echo 'smoke: stack left running'; exit 0; fi
sleep 5   # let the app settle at idle before the ramp's first request

ids=()
for c in app mysql edge; do ids+=("$c=$(docker inspect -f '{{.Id}}' $c)"); done
docker run -d --name sampler --cgroupns=host -v /sys/fs/cgroup:/host-cg:ro -v "$here/sampler.py:/sampler.py:ro" \
  python:3.13-alpine python -u /sampler.py "${ids[@]}" >/dev/null

cp "$here/../k6/benchmark.js" "$run/benchmark.js"
printf '{}\n' > "$run/k6-config.json"
docker run --rm grafana/k6:2.3.0 version > "$run/k6-version.txt"
git -C "$here/.." rev-parse HEAD > "$run/generator-commit.txt"
date -u +%Y-%m-%dT%H:%M:%S.%3NZ > "$run/start-utc.txt"
echo "[$(date +%T)] k6 $profile against $app"
status=0
docker run --rm --name k6 --network $net --cpus 2 --memory 8g --ulimit nofile=65536:65536 -u root \
  -v "$run:/out" -w /out \
  -e K6_WEB_DASHBOARD=true -e K6_WEB_DASHBOARD_PORT=-1 -e K6_WEB_DASHBOARD_PERIOD=1s \
  -e K6_WEB_DASHBOARD_EXPORT=/out/report.html \
  grafana/k6:2.3.0 run --config /out/k6-config.json --include-system-env-vars=false \
  --quiet --no-color --log-output none --summary-mode full \
  --summary-trend-stats 'avg,min,med,max,p(50),p(90),p(95),p(99),p(99.9)' \
  --out json=/out/samples.json.gz \
  --env BASE_URL=http://edge --env PROFILE=$profile /out/benchmark.js > "$run/summary.txt" 2>&1 || status=$?
date -u +%Y-%m-%dT%H:%M:%S.%3NZ > "$run/end-utc.txt"

docker logs sampler > "$run/resources.jsonl" 2>/dev/null || true
docker logs app > "$run/app.log" 2>&1 || true
docker stats --no-stream --format '{{.Name}} {{.CPUPerc}} {{.MemUsage}}' app mysql edge > "$run/idle-after.txt" 2>/dev/null || true
cleanup
echo "[$(date +%T)] done (k6 exit $status): $run"
