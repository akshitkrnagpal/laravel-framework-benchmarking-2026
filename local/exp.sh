#!/usr/bin/env bash
# Adonis alone at 3000 RPS after a 15 s ramp: nginx upstream keepalive 512 (as in the sweeps) vs 4096.
cd "$(dirname "$0")"
until ! pgrep -f sweep8.sh >/dev/null; do sleep 5; done; sleep 3
APPS=adonis-kysely TAG=exp-ka512 REPEATS=1 WARM=15 EDGE_CONF=docker/edge-log.conf ./sweep9.sh "3000" 60s
APPS=adonis-kysely TAG=exp-ka4096 REPEATS=1 WARM=15 EDGE_CONF=docker/edge-log-ka4096.conf ./sweep9.sh "3000" 60s
echo EXP-DONE
