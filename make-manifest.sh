#!/bin/sh
# Run before publishing a new version: ./make-manifest.sh "What's new" "Another change"
# Writes manifest.txt, which the plugin reads when it checks for updates.
cd "$(dirname "$0")" || exit 1
{
    echo "version $(sed -n 's/.*version = "\(.*\)".*/\1/p' _meta.lua)"
    for note in "$@"; do echo "new $note"; done
    for f in *.lua; do echo "file $(sha256sum "$f" | cut -d' ' -f1) $f"; done
} > manifest.txt
