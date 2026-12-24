#!/bin/sh
# Unary Connect benchmarks, BinX against connect-go, on this computer.
#
#   ./run.sh [seconds] [workers] [rounds] [servers|clients]
#
# Servers: each one answers Shop.Put while the connect-go load generator
# calls it from `workers` goroutines (proto and JSON, HTTP/1.1 and h2c).
# Clients: each one calls the connect-go server the same way, then the
# BinX one (over HTTP/2, a connect-go server is what limits them all).
# Prints calls/s, p50 and p99 (µs), and the server's or client's largest
# RSS (MB): of the rounds, the one with the median calls/s. The rounds take
# turns, so a busy moment on the computer isn't charged to one side.
# Needs Go 1.26 (GOTOOLCHAIN=go1.26.0 is enough).
set -e
cd "$(dirname "$0")"
SECONDS_EACH=${1:-10}
WORKERS=${2:-16}
ROUNDS=${3:-3}
ONLY=${4:-}
mkdir -p .bin
(cd go && go build -o ../.bin/bench .)
binx build server.bx -o .bin/server
binx build server.bx -o .bin/server-tuned --unchecked --no-preempt
binx build client.bx -o .bin/client
binx build client.bx -o .bin/client-tuned --unchecked --no-preempt

# Runs "$@" while sampling the RSS of process $WATCH; prints "<output> <MB>".
measure() {
  peak=0
  "$@" > .bin/out &
  run=$!
  while kill -0 $run 2>/dev/null; do
    rss=$(ps -o rss= -p "$WATCH" 2>/dev/null | tr -d ' ')
    [ -n "$rss" ] && [ "$rss" -gt "$peak" ] && peak=$rss
    sleep 0.5
  done
  wait $run
  echo "$(cat .bin/out) $((peak / 1024))"
}

# Of lines "name codec http calls ...", the median one of each name.
median() {
  sort -k1,3 -k4,4n | awk '
    function out() { if (n) print row[int((n + 1) / 2)] }
    { k = $1 " " $2 " " $3; if (k != was) { out(); n = 0; was = k } row[++n] = $0 }
    END { out() }'
}

kinds="proto:h1 json:h1 proto:h2 json:h2"
flags() {
  f=""
  [ "${1%%:*}" = json ] && f="$f -json"
  [ "${1##*:}" = h2 ] && f="$f -h2"
  echo $f
}

if [ "$ONLY" != clients ]; then
  echo "== servers (load: connect-go, $WORKERS callers, ${SECONDS_EACH}s each)"
  echo "server codec http calls/s p50_us p99_us rss_mb"
  for round in $(seq $ROUNDS); do
    for s in "connect-go:.bin/bench server -port 27600" "connect-go-tuned:.bin/bench server -port 27600 -tuned" "binx:.bin/server 27600" "binx-tuned:.bin/server-tuned 27600"; do
      name=${s%%:*}
      ${s#*:} > .bin/server.log 2>&1 &
      WATCH=$!
      sleep 1
      for k in $kinds; do
        echo "$name ${k%%:*} ${k##*:} $(measure .bin/bench load -url http://localhost:27600 $(flags $k) -c $WORKERS -d ${SECONDS_EACH}s)"
      done
      kill $WATCH
      wait $WATCH 2>/dev/null || true
    done
  done | median
fi

[ "$ONLY" != servers ] || exit 0
for server in connect-go binx; do
  command=".bin/server 27600"
  [ "$server" = binx ] || command=".bin/bench server -port 27600"
  echo "== clients (server: $server)"
  echo "client codec http calls/s p50_us p99_us rss_mb"
  $command > .bin/server.log 2>&1 &
  SERVER=$!
  sleep 1
  for round in $(seq $ROUNDS); do
    for k in $kinds; do
      codec=${k%%:*}
      http=${k##*:}
      WATCH=$$
      for c in client client-tuned; do
        .bin/$c 27600 $codec $http $WORKERS $SECONDS_EACH > .bin/out &
        WATCH=$!
        peak=0
        while kill -0 $WATCH 2>/dev/null; do
          rss=$(ps -o rss= -p "$WATCH" 2>/dev/null | tr -d ' ')
          [ -n "$rss" ] && [ "$rss" -gt "$peak" ] && peak=$rss
          sleep 0.5
        done
        wait $WATCH
        echo "binx-$c $codec $http $(cat .bin/out) $((peak / 1024))"
      done
      .bin/bench load -url http://localhost:27600 $(flags $k) -c $WORKERS -d ${SECONDS_EACH}s > .bin/out &
      WATCH=$!
      peak=0
      while kill -0 $WATCH 2>/dev/null; do
        rss=$(ps -o rss= -p "$WATCH" 2>/dev/null | tr -d ' ')
        [ -n "$rss" ] && [ "$rss" -gt "$peak" ] && peak=$rss
        sleep 0.5
      done
      wait $WATCH
      echo "connect-go $codec $http $(cat .bin/out) $((peak / 1024))"
    done
  done | median
  kill $SERVER
  wait $SERVER 2>/dev/null || true
done
