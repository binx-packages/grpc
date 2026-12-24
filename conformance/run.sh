#!/bin/sh
# Runs connectrpc/conformance (v1.0.8) against BinX: as a server (the
# reference client calls it) and as a client (it calls the reference
# servers), without TLS (config.yaml) and with TLS and client
# certificates (config-tls.yaml). Prints each run's count, and fails
# when a case fails (the logs, server.log and the others, say which).
#
#   ./run.sh                   all four
#   ./run.sh server|client     one side, both configs
#
# Needs Go: the runner is built once into .bin/ (or set CONFORMANCE to a
# connectconformance you already have).
set -e
cd "$(dirname "$0")"
mkdir -p .bin
RUNNER=${CONFORMANCE:-.bin/connectconformance}
if [ ! -x "$RUNNER" ]; then
  GOBIN="$PWD/.bin" go install connectrpc.com/conformance/cmd/connectconformance@v1.0.8
fi
RUNNER=$(cd "$(dirname "$RUNNER")" && pwd)/$(basename "$RUNNER")
binx build server.bx -o .bin/server
binx build client.bx -o .bin/client

run() {
  mode=$1
  conf=$2
  log=$3
  extra=""
  [ "$mode" = server ] && extra="--max-servers 2"
  (cd .bin && "$RUNNER" --mode "$mode" --conf "../$conf" $extra -v -- "./$mode") > "$log" 2>&1 || true
  echo "$mode $conf: $(tail -1 "$log")"
  grep -q " passed, 0 failed" "$log" || failed=1
}

failed=0
for mode in ${1:-server client}; do
  run "$mode" config.yaml "$mode.log"
  run "$mode" config-tls.yaml "$mode-tls.log"
done
exit $failed
