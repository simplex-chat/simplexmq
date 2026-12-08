#!/bin/bash

set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "usage: $0 <build dir> [<compiler option>...]" >&2
  exit 1
fi

out=$1
shift
sources=(
  tests/cbits/sntrup761_fixtures.c
  cbits/sntrup761.c
  cbits/simplex_libntruprime/*.c
  cbits/libntruprime-20260717/cryptoint/*[0-9]_optblocker.c
  cbits/sha512.c
  cbits/libbbs/src/shake256.c
  cbits/libbbs/src/sha256.c
  cbits/libbbs/src/compat-string.c
)
includes=(-Icbits -Icbits/simplex_libntruprime -Icbits/libntruprime-20260717/cryptoint -Icbits/libntruprime-20260717/include-build -Icbits/libbbs/src)
mkdir -p "$out"
gcc "$@" -dM -E - < /dev/null | grep -E '^#define (__x86_64__|__i386__|__arm__|__ARM_ARCH|__thumb__|__thumb2__) ' || true
gcc "$@" -O2 -fwrapv "${includes[@]}" -o "$out/sntrup761_fixtures" "${sources[@]}" -lcrypto
"$out/sntrup761_fixtures" tests/fixtures/sntrup761
