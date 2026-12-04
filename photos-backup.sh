#!/bin/bash
set -euo pipefail

case "${1:-backup}" in
    backup|preview) action=${1:-backup} ;;
    *) printf 'Usage: %s [backup|preview]\n' "$0" >&2; exit 2 ;;
esac
if (( $# > 1 )); then
    printf 'Usage: %s [backup|preview]\n' "$0" >&2
    exit 2
fi

folder=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
app="$folder/Photos Backup.app"
if [[ ! -x "$app/Contents/MacOS/PhotosBackup" ]]; then
    printf 'Keep Photos Backup.app next to %s.\n' "$0" >&2
    exit 1
fi

exec /usr/bin/open -a "$app" "photos-backup://$action"
