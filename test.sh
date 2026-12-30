#!/bin/bash
set -eu
cd "$(dirname "$0")"
BUILD="${1:-$PWD/build}"
mkdir -p "$BUILD"
BUILD="$(cd "$BUILD" && pwd -P)"
mkdir -p "$BUILD/cache"
TARGET="$(uname -m)-apple-macosx14.2"
FLAGS=(-swift-version 5 -target "$TARGET" -module-cache-path "$BUILD/cache")
clang -std=c11 -O2 -target "$TARGET" -fsanitize=address,undefined Tests/RenderTests.c -framework CoreAudio -o "$BUILD/render"
"$BUILD/render"
clang -std=c11 -O2 -target "$TARGET" -c AudioBridge.c -o "$BUILD/TestBridge.o"
swiftc "${FLAGS[@]}" -parse-as-library -import-objc-header AudioBridge.h Sources/AppDiscovery.swift Sources/AudioEngine.swift Sources/MixerModel.swift Tests/ModelTests.swift "$BUILD/TestBridge.o" -framework CoreAudio -framework AppKit -o "$BUILD/model-test"
"$BUILD/model-test"
perl -0777 -pe 's/NSRunningApplication\.runningApplications\(withBundleIdentifier:.*?\n +\.first \{ .*? \}/NSRunningApplication.current/; s/try event.sendEvent\(options: .*timeout: 1.5\)/try Fake.request(event)/; s/NSRunningApplication/FakeRunningApp/g' Sources/QuickTimeWindows.swift > "$BUILD/MovieMock.swift"
cat Tests/QuickTimeMock.swift >> "$BUILD/MovieMock.swift"
if grep -q 'sendEvent' "$BUILD/MovieMock.swift"; then exit 1; fi
swiftc "${FLAGS[@]}" -parse-as-library "$BUILD/MovieMock.swift" -o "$BUILD/quicktime-test"
"$BUILD/quicktime-test"
if command -v node > /dev/null; then node Tests/extension.cjs; else echo 'Skipping the optional Node.js extension test.'; fi
swiftc "${FLAGS[@]}" Shared/ChromeProtocol.swift Sources/ChromeWindows.swift Tests/ChromeTests.swift -o "$BUILD/chrome-test"
swiftc "${FLAGS[@]}" Shared/*.swift ChromeHost/main.swift -o "$BUILD/host-test"
"$BUILD/chrome-test" "$BUILD/host-test"
