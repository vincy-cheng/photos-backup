#!/bin/bash
set -euo pipefail
source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
app=${1:-"$source_dir/../Photos Backup.app"}
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$source_dir/Info.plist" "$app/Contents/Info.plist"
cp "$source_dir/PhotosBackup.icns" "$app/Contents/Resources/PhotosBackup.icns"
/usr/bin/xcrun swiftc -parse-as-library -O \
    -module-cache-path "${TMPDIR:-/tmp}/photos-backup-swift-cache" \
    -target "$(/usr/bin/uname -m)-apple-macos26.0" \
    "$source_dir/PhotosBackup.swift" "$source_dir/BackupIndex.swift" "$source_dir/BackupDestination.swift" -o "$app/Contents/MacOS/PhotosBackup"
/usr/bin/codesign --force --sign - --entitlements "$source_dir/Sandbox.entitlements" "$app"
/usr/bin/codesign --verify --strict "$app"
