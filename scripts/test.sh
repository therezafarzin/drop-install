#!/bin/bash
# Runs the DropInstallCore unit tests. Requires Xcode or the Swift 6 toolchain.
set -euo pipefail
cd "$(dirname "$0")/.."
swift test
