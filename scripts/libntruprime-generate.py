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


def read_api():
    sizes, prototypes = {}, {}
    for line in open(os.path.join(SRC, "api")):
        line = line.strip()
        if line.startswith("#define crypto_"):
            _, o, p, size = line.split()[1].split("_", 3)
            sizes.setdefault((o, p), []).append((size, line.split()[2]))
        elif line.endswith(");"):
            rettype, fun, args = re.match(r"(\w+) crypto_(\w+)\((.*)\);", line).groups()
            prototypes.setdefault(fun.split("_")[0], []).append((rettype, fun, args))
    return sizes, prototypes


def write(path, lines):
    with open(os.path.join(OUT, path), "w") as f:
        f.write("".join(line + "\n" for line in lines))


def copy_implementation(o, p, i):
    src = os.path.join(SRC, "crypto_" + o, p, i)
    dst = os.path.join(OUT, "%s_%s_%s" % (o, p, i))
    os.makedirs(dst)
    for name in sorted(os.listdir(src)):
        if name.endswith((".c", ".h")):
            shutil.copyfile(os.path.join(src, name), os.path.join(dst, name))


def operation_header(o, prototypes):
    names = ["#define crypto_%s CRYPTO_NAMESPACE(%s)" % (f, f) for _, f, _ in prototypes]
    externs = ["extern %s crypto_%s(%s);" % proto for proto in prototypes]
    return ["#ifndef crypto_%s_h" % o, "#define crypto_%s_h" % o, ""] + names + [""] + externs + ["", "#endif"]


def primitive_header(o, p, prototypes, sizes):
    funs = [(rettype, f.replace(o, o + "_" + p, 1), args) for rettype, f, args in prototypes]
    names = ["#define crypto_%s %s_%s" % (f, NAMESPACE, f) for _, f, _ in funs]
    defines = ["#define crypto_%s_%s_%s %s" % (o, p, size, value) for size, value in sizes]
    externs = ["extern %s crypto_%s(%s);" % fun for fun in funs]
    guard = "crypto_%s_%s_h" % (o, p)
    return ["#ifndef " + guard, "#define " + guard, ""] + names + [""] + defines + [""] + externs + ["", "#endif"]


def implementation_wrapper(o, p, i, source, sizes):
    used = re.findall(r"crypto_%s_([A-Z]+)\b" % o, open(os.path.join(SRC, "crypto_" + o, p, i, source)).read())
    defines = ["#define crypto_%s_%s %s" % (o, size, value) for size, value in sorted(sizes) if size in used]
    namespace = "#define CRYPTO_NAMESPACE(name) %s_##name##_%s" % (NAMESPACE, p)
    return [namespace] + defines + ['#include "%s_%s_%s/%s"' % (o, p, i, source)]


sizes, prototypes = read_api()
shutil.rmtree(OUT, ignore_errors=True)
os.makedirs(OUT)
for name, text in GLUE.items():
    write(name, text.splitlines())
for o in sorted({o for o, _, _, _ in IMPLEMENTATIONS if o != "kem"}):
    write("crypto_%s.h" % o, operation_header(o, prototypes[o]))
for o, p, i, source in IMPLEMENTATIONS:
    copy_implementation(o, p, i)
    if o != "kem":
        write("crypto_%s_%s.h" % (o, p), primitive_header(o, p, prototypes[o], sizes.get((o, p), [])))
        write("%s_%s.c" % (o, p), implementation_wrapper(o, p, i, source, sizes.get((o, p), [])))
