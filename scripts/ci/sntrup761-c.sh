#!/bin/bash

set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: $0 <build dir> <target: x86-64, i686, armv7-arm or armv7-thumb>..." >&2
  exit 1
fi

out=$1
shift
fixtures=tests/fixtures/sntrup761
sources=(
  tests/cbits/sntrup761_fixtures.c
  cbits/simplex_sntrup761.c
  cbits/simplex_libntruprime/*.c
  cbits/libntruprime/cryptoint/*_optblocker.c
  cbits/libntruprime/crypto_hash/sha512/ref/hash.c
  cbits/libntruprime/crypto_hashblocks/sha512/compact/blocks.c
  cbits/libbbs/src/shake256.c
  cbits/libbbs/src/sha256.c
  cbits/libbbs/src/compat-string.c
)
includes=(-Itests/cbits -Icbits -Icbits/simplex_libntruprime -Icbits/libntruprime/cryptoint -Icbits/libntruprime/include-build -Icbits/libbbs/src)
mkdir -p "$out"

check() {
  local name=$1 runner=$2 cc=$3
  shift 3
  echo "== $name: $cc $*"
  "$cc" "$@" -dM -E - < /dev/null | grep -E '^#define (__x86_64__|__i386__|__arm__|__ARM_ARCH|__thumb__|__thumb2__) ' || true
  "$cc" "$@" -O2 -fwrapv "${includes[@]}" -o "$out/$name" "${sources[@]}"
  $runner "$out/$name" "$fixtures"
}

for target in "$@"; do
  case $target in
    x86-64) check x86-64 "" gcc ;;
    i686) check i686 "" gcc -m32 ;;
    armv7-arm) check armv7-arm qemu-arm arm-linux-gnueabihf-gcc -static -marm -march=armv7-a+fp ;;
    armv7-thumb) check armv7-thumb qemu-arm arm-linux-gnueabihf-gcc -static -mthumb -march=armv7-a+fp ;;
    *)
      echo "unknown target: $target" >&2
      exit 1
      ;;
  esac
done
