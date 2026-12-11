#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/watcher-check.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT
swiftc Sources/WatcherCore/AccessLog.swift Tests/Checks.swift -o "$tmp/check"
"$tmp/check"
