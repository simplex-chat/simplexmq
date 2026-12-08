#!/bin/bash

set -euo pipefail

dir=cbits/libntruprime
hashes() { grep '^[0-9a-f]\{64\}  ' "$dir/SOURCE"; }
files() { hashes | cut -c 67-; }

case $# in
  0)
    hashes | (cd "$dir" && sha256sum --check --strict --quiet)
    diff <(files | sort) <(cd "$dir" && find . -type f ! -name SOURCE | cut -c 3- | sort)
    ;;
  2)
    version=$1
    url="https://libntruprime.cr.yp.to/libntruprime-$version.tar.gz"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL -o "$tmp/libntruprime.tar.gz" "$url"
    echo "$2  $tmp/libntruprime.tar.gz" | sha256sum --check --quiet
    tar -xzf "$tmp/libntruprime.tar.gz" -C "$tmp"
    paths=$(files)
    for f in $paths; do
      cp -L "$tmp/libntruprime-$version/$f" "$dir/$f"
    done
    {
      echo "version $version"
      echo "url $url"
      echo "sha256 $2"
      echo
      (cd "$dir" && sha256sum $paths)
    } > "$dir/SOURCE"
    touch cbits/simplex_sntrup761.c cbits/simplex_libntruprime/*.c
    ;;
  *)
    echo "usage: $0 [<version> <SHA-256 of libntruprime-<version>.tar.gz>]" >&2
    exit 1
    ;;
esac
