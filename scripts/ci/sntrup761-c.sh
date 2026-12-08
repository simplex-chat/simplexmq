#!/bin/bash

set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "usage: $0 <build dir> [<compiler option>...]" >&2
  exit 1
fi

out=$1
shift

library_field() {
  awk -v field="  $1:" '
    /^library/ { library = 1; next }
    /^[^ ]/ { library = 0 }
    library && index($0, field) == 1 { taking = 1; print substr($0, length(field) + 1); next }
    library && taking && /^     / { print; next }
    { taking = 0 }
  ' simplexmq.cabal | xargs -n 1
}

submodules=$(sed -n 's/^[[:space:]]*path = //p' .gitmodules)
in_submodule() {
  local submodule
  for submodule in $submodules; do
    [[ $1 == "$submodule"/* ]] && return 0
  done
  return 1
}

sources=(
  tests/cbits/sntrup761_fixtures.c
  cbits/libbbs/src/shake256.c
  cbits/libbbs/src/sha256.c
  cbits/libbbs/src/compat-string.c
)
for source in $(library_field c-sources); do
  in_submodule "$source" || sources+=("$source")
done
includes=(-Icbits/libbbs/src $(library_field include-dirs | sed 's/^/-I/'))
options=($(library_field cc-options))
mkdir -p "$out"
gcc "$@" -dM -E - < /dev/null | grep -E '^#define (__x86_64__|__i386__|__arm__|__ARM_ARCH|__thumb__|__thumb2__) ' || true
gcc "$@" -O2 "${options[@]}" "${includes[@]}" -o "$out/sntrup761_fixtures" "${sources[@]}" -lcrypto
"$out/sntrup761_fixtures" tests/fixtures/sntrup761
