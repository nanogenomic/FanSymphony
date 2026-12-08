#!/usr/bin/env bash
set -euo pipefail
# Compile and run FanSymphony's read-only network & hardware autodiscovery probe on macOS.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT/build"
swiftc -swift-version 5 -O -target arm64-apple-macosx14.0 -parse-as-library \
  -framework Foundation \
  "$ROOT/Sources/Remote/NetworkDiscovery.swift" \
  "$ROOT/scripts/run_discovery_probe.swift" \
  -o "$ROOT/build/DiscoveryProbe"
exec "$ROOT/build/DiscoveryProbe" "$@"
