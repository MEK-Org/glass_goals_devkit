#!/bin/bash
# usage: capture.sh BUILD_WEB_DIR OUT_PREFIX  -> OUT_PREFIX-dpr1/, OUT_PREFIX-dpr2/
set -u
W=/home/siliconfamiliar_ismattkelleraliv/.rusa/workers/8fb8a4de-1acf-473a-914b-3ccbce54a734
python3 -m http.server 8527 -d "$1" >/dev/null 2>&1 & srv=$!
sleep 1
for d in 1 2; do DPR=$d timeout 300 node $W/scripts-527/live.mjs http://localhost:8527/ "$2-dpr$d" $W/scripts-527/capture.json; done
kill $srv
