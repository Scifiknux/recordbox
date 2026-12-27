#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -O -whole-module-optimization \
    mobile/RecordboxMobile/Sources/{LibraryModel,LibrarySync,DeviceLibrary,LegacyDeviceLibrary,AudioAnalysis,AudioImport,WaveformData}.swift \
    mobile/Tests/CatalogScaleTests.swift -o "$work/catalog-scale"
"$work/catalog-scale"
