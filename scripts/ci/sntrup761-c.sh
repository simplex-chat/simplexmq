#!/bin/bash

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <build dir>" >&2
  exit 1
fi

out=$1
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

build() {
  local name=$1 cc=$2
  shift 2
  echo "== $name: $cc $*"
  "$cc" "$@" -dM -E - < /dev/null | grep -E '^#define (__x86_64__|__i386__|__arm__|__ARM_ARCH|__thumb__|__thumb2__) ' || true
  "$cc" "$@" -O2 -fwrapv "${includes[@]}" -o "$out/$name" "${sources[@]}"
}

build x86-64 gcc
build i686 gcc -m32
build armv7-arm arm-linux-gnueabihf-gcc -static -marm -march=armv7-a
build armv7-thumb arm-linux-gnueabihf-gcc -static -mthumb -march=armv7-a

for name in x86-64 i686; do
  echo "== $name"
  "$out/$name" "$fixtures"
done
for name in armv7-arm armv7-thumb; do
  echo "== $name, qemu-arm"
  qemu-arm "$out/$name" "$fixtures"
done
