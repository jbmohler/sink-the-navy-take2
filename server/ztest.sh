#!/bin/sh
# Run zig in Docker against a read-only copy of server/. Usage: ./ztest.sh build test
cd "$(dirname "$0")"
exec docker run --rm -v "$PWD":/src/server:ro -v stn-zig-cache:/root/.cache/zig stn-zig \
  sh -c 'cp -r /src/server /tmp/s && cd /tmp/s && zig "$@" 2>&1' zig "$@"
