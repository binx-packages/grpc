#!/bin/sh
# Remakes reflect/*.desc, the descriptors the reflection tests serve, with
# Google's protoc: ./testdata/make.sh (needs protoc).
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

for name in money orders; do
  protoc -I reflect --descriptor_set_out="$tmp/$name.set" "shop/$name.proto"
  binx run unwrap.bx "$tmp/$name.set" "reflect/$name.desc"
done

# connect/shop.desc, the Connect tests' service (with its method options,
# which `binx protoc` leaves out).
protoc -I connect --descriptor_set_out="$tmp/shop.set" connect/shop.proto
binx run unwrap.bx "$tmp/shop.set" connect/shop.desc
