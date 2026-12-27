#!/bin/sh
# Runs a probe together with the app files it names in its "// uses:" lines, so it measures with the app's own rules:
#   scripts/probe.sh ddc write 4268:41083 burst
set -eu
cd "$(dirname "$0")/.."
name=$1; shift
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
# A file, not a pipe: a probe can still read the keyboard.
# shellcheck disable=SC2046
cat $(sed -n 's#^// uses: ##p' "scripts/$name-probe.swift") "scripts/$name-probe.swift" > "$dir/$name.swift"
swift -swift-version 6 -import-objc-header Crisp/Crisp-Bridging-Header.h "$dir/$name.swift" "$@"
