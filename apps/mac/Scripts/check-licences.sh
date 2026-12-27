#!/bin/bash
# Checks that the licences screen names the versions the app is built with.
set -euo pipefail
cd "$(dirname "$0")/.."
resolved=Couchlight.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
screen=App/About/LicencesView.swift
fail=0
check() {
  version=$(python3 -c "import json,sys; print(next(p['state']['version'] for p in json.load(open('$resolved'))['pins'] if p['identity']=='$1'))")
  grep -qF "$2$version" "$screen" || { echo "The licences screen does not name $1 $version"; fail=1; }
}
check aetherengine "AetherEngine "
check ffmpegbuild "FFmpegBuild/tree/"
check libdovi "libdovi "
check grdb.swift "GRDB "
for text in $(grep -o 'texts: \[[^]]*\]' "$screen" | grep -o '"[^"]*"' | tr -d '"' | sort -u); do
  [ -s "App/About/Licences/$text.txt" ] || { echo "Missing licence text: $text"; fail=1; }
done
exit $fail
