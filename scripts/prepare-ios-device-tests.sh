#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

sdk_fixtures=.build/ios-device-tests/sdk/DeviceFixtures
kit_snapshot=.build/ios-device-tests/kit/DeviceFixtures/AonsokuKitSource
bundler=packages/core-protocol/scripts/build-bundle.mjs

node "$bundler" packages/core/src/quickjs-entry.ts packages/core/dist/aonsoku-core.bundle.js
node packages/core/scripts/sync-native-bundle.mjs
node packages/core/scripts/build-contract-vectors.mjs
bash scripts/fetch-quickjs-ng.sh

node "$bundler" packages/core/src/phase0-entry.ts "$sdk_fixtures/phase0-entry.bundle.js"
node "$bundler" native/sdk-swift/Tests/EffectRpcSDKTests/Fixtures/duplex.ts "$sdk_fixtures/duplex.bundle.js"
rm -f "$sdk_fixtures/phase0-entry.bundle.js.map" "$sdk_fixtures/duplex.bundle.js.map"
cp native/fixtures/core-contract-vectors.json "$sdk_fixtures/"

# Copy only the inputs of the boundary scan into the signed test resources.
rm -rf "$kit_snapshot"
mkdir -p "$kit_snapshot/Sources/AonsokuKit"
cp ios/AonsokuKit/Package.swift "$kit_snapshot/"
find ios/AonsokuKit/Sources/AonsokuKit -name '*.swift' -type f -print0 |
    while IFS= read -r -d '' source; do
        destination="$kit_snapshot/${source#ios/AonsokuKit/}"
        mkdir -p "$(dirname "$destination")"
        cp "$source" "$destination"
    done
