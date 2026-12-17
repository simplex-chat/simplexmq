#!/bin/bash

set -euo pipefail

{ read -r url; read -r sha256; read -r path; } < tests/fixtures/sntrup761/SOURCE
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/package.tar.gz" "$url"
echo "$sha256  $tmp/package.tar.gz" | sha256sum -c
tar -xzOf "$tmp/package.tar.gz" "$path" | cmp - tests/fixtures/sntrup761/kat_kem.rsp
