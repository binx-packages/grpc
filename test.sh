#!/bin/sh
# Runs the package's tests with coverage: ./test.sh [binx test arguments]
#
# Every line must run (100%). One test waits 31 s (a finished stream is
# forgotten after 30 s), hence the longer time limit.
set -eu
cd "$(dirname "$0")"

binx test --coverage --min 100 --timeout 40 "$@"
