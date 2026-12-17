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
    [[ $submodule != cbits/libntruprime && $1 == "$submodule"/* ]] && return 0
  done
  return 1
}

sources=()
for source in $(library_field c-sources); do
  in_submodule "$source" || sources+=("$source")
done
includes=($(library_field include-dirs | sed 's/^/-I/'))
cc=("${CC:-gcc}" "$@" -O2 $(library_field cc-options))
read -r url < cbits/libntruprime-SOURCE
release=cbits/libntruprime/$(basename "$url" .tar.gz)
generated=($(printf '%s\n' "${sources[@]}" | sed -n 's|^cbits/libntruprime/simplex_libntruprime/\(.*\)\.c$|\1|p'))
if [ "${#generated[@]}" -eq 0 ]; then
  echo "simplexmq.cabal lists no c-sources in cbits/libntruprime/simplex_libntruprime" >&2
  exit 1
fi
primitives=("${generated[@]}" kem_sntrup761)

"${cc[@]}" -dM -E - < /dev/null | grep -E '^#define (__GNUC__|__x86_64__|__i386__|__aarch64__|__arm__|__ARM_ARCH|__thumb__|__thumb2__) ' || true
mkdir -p "$out/include"
echo 'extern void randombytes(void *,long long);' > "$out/include/randombytes.h"
{
  cat << EOF
#include <string.h>
#include <randombytes.h>
#include "sntrup761.h"

#define ntruprime_version "$(cat "$release/version")"
#define ntruprime_arch "$("${cc[@]}" -dumpmachine)"
#define ntruprime_cpuid(cpuid, n) memset(cpuid, 0, (n) * sizeof *(cpuid))

static void ntruprime_test_skip(void) {}

static void ntruprime_kem_sntrup761_keypair(unsigned char *pk, unsigned char *sk) {
  unsigned char random[SNTRUP761_KEYPAIR_RANDOM_SIZE];
  randombytes(random, sizeof random);
  sntrup761_keypair(pk, sk, random);
}

static void ntruprime_kem_sntrup761_enc(unsigned char *c, unsigned char *k, const unsigned char *pk) {
  unsigned char random[SNTRUP761_ENC_RANDOM_SIZE];
  randombytes(random, sizeof random);
  sntrup761_enc(c, k, pk, random);
}

#define ntruprime_kem_sntrup761_dec sntrup761_dec
#define ntruprime_dispatch_kem_sntrup761_keypair(impl) 0
#define ntruprime_dispatch_kem_sntrup761_enc(impl) 0
#define ntruprime_dispatch_kem_sntrup761_dec(impl) 0
EOF
  sed -n 's/^#define crypto_kem_sntrup761_/#define ntruprime_kem_sntrup761_/p' "$release/api"
  for primitive in "${generated[@]}"; do
    sed 's/crypto_/ntruprime_/g' "cbits/libntruprime/simplex_libntruprime/crypto_$primitive.h"
  done
  for primitive in $(sed -n 's|^crypto_\([a-z]*\)/\([a-z0-9]*\) .*|\1_\2|p' "$release/api"); do
    if [[ " ${primitives[*]} " == *" $primitive "* ]]; then
      echo "#define ntruprime_numimpl_$primitive() 0"
    else
      echo "#define ntruprime_numimpl_$primitive() -1"
      echo "#define ntruprime_$primitive 0"
      echo "#define ntruprime_test_${primitive/_/} ntruprime_test_skip"
    fi
    echo "#define ntruprime_${primitive}_implementation() \"simplexmq\""
    echo "#define ntruprime_${primitive}_compiler() \"${cc[*]}\""
    echo "#define ntruprime_dispatch_$primitive(impl) 0"
    echo "#define ntruprime_dispatch_${primitive}_implementation(impl) \"\""
    echo "#define ntruprime_dispatch_${primitive}_compiler(impl) \"\""
  done
} > "$out/include/ntruprime.h"

objects=()
for name in ntruprime-test "${primitives[@]/#/ntruprime-test_}"; do
  [[ $name != ntruprime-test_verify_* ]] || continue
  objects+=("$out/$name.o")
  "${cc[@]}" -I"$out/include" "${includes[@]}" -c -o "$out/$name.o" "$release/command/$name.c"
done
"${cc[@]}" "${includes[@]}" -o "$out/ntruprime-test" "${sources[@]}" "${objects[@]}" -lcrypto
printf '%s\n' "${primitives[@]/_/ }" | xargs -P "$(nproc)" -L 1 sh -c 'output=$("$0" "$@"); status=$?; echo "$output"; case $output in *"${1}_${2} selected implementation"*) exit $status ;; esac; exit 1' "$out/ntruprime-test"
