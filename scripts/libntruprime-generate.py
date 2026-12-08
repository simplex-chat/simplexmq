#!/usr/bin/env python3

import os
import re
import shutil

SRC = "cbits/libntruprime-20260717"
OUT = "cbits/simplex_libntruprime"
NAMESPACE = "simplex_libntruprime"
IMPLEMENTATIONS = [
    ("core", "inv3sntrup761", "bits64", "recip.c"),
    ("core", "invsntrup761", "portable", "recip.c"),
    ("core", "mult3sntrup761", "compact", "mult.c"),
    ("core", "multsntrup761", "compact", "mult.c"),
    ("core", "scale3sntrup761", "ref", "core.c"),
    ("core", "weightsntrup761", "ref", "weight.c"),
    ("core", "wforcesntrup761", "simpler", "wforce.c"),
    ("decode", "761x1531", "int16", "decode.c"),
    ("decode", "761x3", "ref", "decode.c"),
    ("decode", "761x4591", "int16", "decode.c"),
    ("decode", "761xint16", "ref", "decode.c"),
    ("decode", "761xint32", "ref", "decode.c"),
    ("decode", "int16", "ref", "decode.c"),
    ("encode", "761x1531", "portable", "encode.c"),
    ("encode", "761x1531round", "ref", "encode.c"),
    ("encode", "761x3", "ref", "encode.c"),
    ("encode", "761x4591", "portable", "encode.c"),
    ("encode", "761xfreeze3", "ref", "encode.c"),
    ("encode", "761xint16", "ref", "encode.c"),
    ("encode", "int16", "ref", "encode.c"),
    ("sort", "int32", "portable4", "sort.c"),
    ("sort", "uint32", "useint32", "sort.c"),
    ("verify", "1039", "ref", "verify.c"),
    ("kem", "sntrup761", "factored", "kem.c"),
]
GLUE = {
    "crypto_kem.h": "static void crypto_kem_keypair(unsigned char *,unsigned char *);\n"
    "static void crypto_kem_enc(unsigned char *,unsigned char *,const unsigned char *);\n"
    "static void crypto_kem_dec(unsigned char *,const unsigned char *,const unsigned char *);\n",
    "crypto_hash_sha512.h": '#include "../sha512.h"\n',
    "randombytes.h": "#define randombytes draw_random\n",
}

sizes, prototypes = {}, {}
for line in open(os.path.join(SRC, "api")):
    line = line.strip()
    if line.startswith("#define crypto_"):
        o, p = line.split()[1].split("_")[1:3]
        sizes.setdefault((o, p), []).append(line)
    elif line.endswith(");"):
        rettype, fun, args = re.match(r"(\w+) crypto_(\w+)\((.*)\);", line).groups()
        prototypes.setdefault(fun.split("_")[0], []).append((rettype, fun, args))


def write(path, text):
    with open(os.path.join(OUT, path), "w") as f:
        f.write(text)


shutil.rmtree(OUT, ignore_errors=True)
os.makedirs(OUT)
for name, text in GLUE.items():
    write(name, text)
for o, p, i, c in IMPLEMENTATIONS:
    impl = "%s_%s_%s" % (o, p, i)
    os.makedirs(os.path.join(OUT, impl))
    implsrc = os.path.join(SRC, "crypto_%s" % o, p, i)
    for fn in sorted(os.listdir(implsrc)):
        if fn.endswith((".c", ".h")):
            shutil.copyfile(os.path.join(implsrc, fn), os.path.join(OUT, impl, fn))
    if o == "kem":
        continue
    generic = ["#ifndef crypto_%s_h\n#define crypto_%s_h\n\n" % (o, o)]
    generic += ["#define crypto_%s CRYPTO_NAMESPACE(%s)\n" % (f, f) for _, f, _ in prototypes[o]]
    generic += ["\n"] + ["extern %s crypto_%s(%s);\n" % proto for proto in prototypes[o]] + ["\n#endif\n"]
    write("crypto_%s.h" % o, "".join(generic))
    primitive = ["#ifndef crypto_%s_%s_h\n#define crypto_%s_%s_h\n\n" % (o, p, o, p)]
    for _, f, _ in prototypes[o]:
        name = f.replace(o, "%s_%s" % (o, p), 1)
        primitive += ["#define crypto_%s %s_%s\n" % (name, NAMESPACE, name)]
    primitive += ["\n"] + [s + "\n" for s in sizes.get((o, p), [])] + ["\n"]
    for rettype, f, args in prototypes[o]:
        primitive += ["extern %s crypto_%s(%s);\n" % (rettype, f.replace(o, "%s_%s" % (o, p), 1), args)]
    write("crypto_%s_%s.h" % (o, p), "".join(primitive + ["\n#endif\n"]))
    used = set(re.findall(r"crypto_%s_([A-Z]+)\b" % o, open(os.path.join(implsrc, c)).read()))
    wrapper = ["#define CRYPTO_NAMESPACE(name) %s_##name##_%s\n" % (NAMESPACE, p)]
    wrapper += ["#define crypto_%s_%s %s\n" % (o, s, v) for s, v in sorted(
        (s.split()[1].split("_", 3)[3], s.split()[2]) for s in sizes.get((o, p), [])) if s in used]
    wrapper += ['#include "%s/%s"\n' % (impl, c)]
    write("%s_%s.c" % (o, p), "".join(wrapper))
