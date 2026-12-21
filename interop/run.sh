#!/bin/sh
# gRPC's interop tests, both ways, against Google's own Go implementation:
# its official test client calls server.bx, and client.bx calls its
# official test server. Needs Go (the versions in go/go.mod are built).
# ./run.sh, from anywhere.
set -eu
cd "$(dirname "$0")"

# The code for gRPC's test service, made fresh.
binx protoc -I proto proto/grpc/testing/test.proto -o . >/dev/null

# Google's interop client and server, at the version go/go.mod names.
mkdir -p .bin
(cd go && go build -o ../.bin/go-client google.golang.org/grpc/interop/client \
  && go build -o ../.bin/go-server google.golang.org/grpc/interop/server)
binx build server.bx -o .bin/server >/dev/null
binx build client.bx -o .bin/client >/dev/null

# Ports for this run.
bx_port=${BX_PORT:-47590}
go_port=${GO_PORT:-47591}
.bin/server "$bx_port" &
bx_pid=$!
.bin/go-server -port "$go_port" &
go_pid=$!
trap 'kill $bx_pid $go_pid 2>/dev/null || true' EXIT
sleep 1

failed=0

echo "== Go's client, BinX's server"
for t in empty_unary large_unary client_streaming server_streaming ping_pong \
  empty_stream timeout_on_sleeping_server cancel_after_begin \
  cancel_after_first_response status_code_and_message special_status_message \
  custom_metadata unimplemented_method unimplemented_service; do
  if .bin/go-client -server_port="$bx_port" -test_case="$t" >/dev/null 2>.bin/err.txt; then
    echo "PASS $t"
  else
    echo "FAIL $t: $(tail -1 .bin/err.txt)"
    failed=1
  fi
done

echo "== BinX's client, Go's server"
.bin/client "$go_port" | tee .bin/client.txt
if grep -q "^FAIL" .bin/client.txt || [ "$(grep -c '^PASS' .bin/client.txt)" -lt 16 ]; then
  failed=1
fi

exit $failed
