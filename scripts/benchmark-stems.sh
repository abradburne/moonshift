#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build/module-cache build/tests
xcrun swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 -module-cache-path "$PWD/build/module-cache" \
  native/Engine/*.swift tests/benchmark/StemBenchmark.swift -o build/tests/stem-benchmark
build/tests/stem-benchmark "$@"
