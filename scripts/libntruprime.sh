#!/bin/bash

set -euo pipefail

{ read -r url; read -r sha256; } < cbits/libntruprime-SOURCE
release=$(basename "$url" .tar.gz)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/$release.tar.gz" "$url"
echo "$sha256  $tmp/$release.tar.gz" | sha256sum --check --strict --quiet
tar -xzf "$tmp/$release.tar.gz" -C "$tmp"
diff -r --no-dereference "$tmp/$release" "cbits/$release"
echo "cbits/$release equals $url"
