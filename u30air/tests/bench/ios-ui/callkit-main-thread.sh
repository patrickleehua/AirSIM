#!/bin/sh
# The closures that CallKitController.performStart hands to
# CallKitActionCoordinator.perform change @Published state, so they must run on the
# main thread. They did not before this branch (nor in upstream v0.9.13), and a
# simultaneous change on the main thread then deadlocked the app.
# Exits 1 if the defect is back. macOS only; compiles the app's own source.
set -eu
REPO=$(CDPATH= cd -- "$(dirname -- "$0")/../../../.." && pwd)
TMP=$(mktemp -d /tmp/airsim-callkit.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
{
  echo 'import Foundation'
  awk '/^@MainActor$/{held=$0; next} /^enum CallKitActionCoordinator /{if(held)print held; on=1} {held=""} on{print} on&&/^}/{exit}' \
    "$REPO/iOS/AirSIM/CallKitController.swift"
  cat <<'SWIFT'
func onMain() -> Bool { pthread_main_np() != 0 }
@MainActor func performStart() async throws -> [String: Bool] {
    var seen: [String: Bool] = [:]
    _ = try await CallKitActionCoordinator.perform(
        prepare: { seen["prepare"] = onMain() }, fulfill: { seen["fulfill"] = onMain() }, backend: {})
    return seen
}
@main struct Main {
    static func main() async throws {
        let seen = try await performStart()
        print("on the main thread:", seen)
        exit(seen == ["prepare": true, "fulfill": true] ? 0 : 1)
    }
}
SWIFT
} >"$TMP/repro.swift"
grep -q 'enum CallKitActionCoordinator' "$TMP/repro.swift" || { echo 'CallKitActionCoordinator moved' >&2; exit 2; }
xcrun swiftc -swift-version 5 -parse-as-library -suppress-warnings -module-cache-path "$TMP/cache" -o "$TMP/repro" "$TMP/repro.swift"
"$TMP/repro"
