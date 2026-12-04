#!/usr/bin/env bash
# Runs after the Laravel Rust ramp: build Laravel Go (nothing being measured), then the other ramps in sequence.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); cd "$here/.."
log() { echo "[$(date +%T)] $*"; }
while docker ps --format '{{.Names}}' | grep -qx k6; do sleep 15; done
sleep 5
log "rust ramp finished; building laravel-go image"
if docker build -q -t bench/laravel-go -f local/docker/laravel-go.Dockerfile laravel-go > local/results/build-go.log 2>&1; then
  log "laravel-go image built; smoke test"
  if SMOKE=1 local/run.sh laravel-go smoke > local/results/smoke-go.log 2>&1 \
     && curl -sf --compressed -H 'Host: edge' -H 'Accept-Encoding: gzip' http://127.0.0.1:18080/api/v1/chirps/7 >> local/results/smoke-go.log \
     && curl -sf --compressed -H 'Host: edge' -H 'Accept-Encoding: gzip' 'http://127.0.0.1:18080/api/v1/chirps?page=2' | head -c 600 >> local/results/smoke-go.log; then
    go_ok=1; log "laravel-go smoke ok"
  else
    go_ok=0; log "laravel-go smoke FAILED (see smoke-go.log)"
  fi
  docker rm -f app edge mysql >/dev/null 2>&1
else
  go_ok=0; log "laravel-go build FAILED (see build-go.log)"
fi
for app in adonis-kysely laravel-php laravel-go; do
  [ "$app" = laravel-go ] && [ "$go_ok" != 1 ] && { log "skipping laravel-go"; continue; }
  log "ramp $app"
  local/run.sh "$app" ramp 2>&1 | grep -v -i -E '^(server|date|content-|transfer-|connection|vary|access-|x-|cache-|set-cookie|strict-)' 
done
log "queue finished"
