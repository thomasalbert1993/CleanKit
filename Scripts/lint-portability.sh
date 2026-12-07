#!/usr/bin/env bash
# Fails when a source file of the portable core (CleanKitCore) uses something that does not exist
# outside Darwin, or guards on the OS instead of on module availability.
#
# Usage: Scripts/lint-portability.sh [Sources directory]

set -euo pipefail

sources="${1:-$(dirname "$0")/../Sources/CleanKitCore}"
status=0

report() {
    # $1: label, $2: grep pattern
    local matches
    matches=$(grep -rnE --include='*.swift' -- "$2" "$sources" || true)
    if [[ -n "$matches" ]]; then
        echo "✗ $1"
        echo "$matches" | sed 's/^/    /'
        status=1
    fi
}

report "Apple-only import" '^\s*(@_exported\s+)?import\s+(UIKit|AppKit|SwiftUI|Combine|CoreData|CoreGraphics|CryptoKit|CommonCrypto|os|ObjectiveC|Darwin)\b'
report "OS guard (use canImport(ObjectiveC) / canImport(Darwin))" '#if\s+.*\bos\((Linux|macOS|iOS|Android|Windows)\)'
report "Objective-C runtime or CoreFoundation type checks" '\b(NSObject|objc_sync_enter|objc_sync_exit|CFGetTypeID|CFBooleanGetTypeID)\b'

if [[ $status -eq 0 ]]; then
    echo "✓ portability lint passed ($sources)"
fi
exit $status
