#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
#
# Builds and runs a program that fetches `chdb`, `chdb.arrow`, `chdb.session`
# and `chdb.udf` from Git, as every program outside this repository does.
#
# Inside the workspace the packages are siblings, and Blood is lenient with
# siblings. A fetched package is held to more: a function it defines for C to
# call may use only an `extern service` of its own package, and the program
# has to approve that function by name. Neither rule shows in `blood check`
# or `blood test` here; an earlier layout of `chdb.udf` passed both and could
# not be fetched at all. So this script commits the working tree to a
# throw-away repository under $TMPDIR, tags it, and builds fetched/consumer
# against that tag. Nothing is written to this repository.
#
# Usage: fetched/run.sh        (needs `blood` and `git` on PATH, and libchdb)
set -eu

here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
work=$(mktemp -d "${TMPDIR:-/tmp}/chdb-fetched.XXXXXX")
trap 'rm -rf "$work"' EXIT

# A throw-away repository holding the tree as it is now.
mkdir "$work/repo" "$work/consumer"
(cd "$root" && tar cf - --exclude=.blood --exclude=.git .) | (cd "$work/repo" && tar xf -)
(
    cd "$work/repo"
    git init -q .
    git add -A .
    git -c user.name=check -c user.email=check@example.invalid commit -q -m "working tree"
    git tag v0.0.0
)

toolchain=$(sed -n 's/.*toolchain: *"\([^"]*\)".*/\1/p' "$root/workspace.blood")
url="file://$work/repo"
cp "$here/consumer/main.blood" "$work/consumer/"
# What a program writes to depend on the packages, with no approval more
# than is needed. `allow_ffi` on `chdb` is its consent to link libchdb.
# `chdb.arrow` and `chdb.session` have no C code of their own, but their
# functions call chDB through `chdb`, and Blood asks for `allow_ffi` on every
# fetched package that does. `chdb.session` creates and removes a directory,
# for which it is granted the file system and the environment. `chdb.udf`
# defines two C functions for chDB to call, which `allow_callbacks` approves
# by name.
cat > "$work/consumer/package.blood" <<PACKAGE
Package {
    name: "consumer"
    version: "0.0.0"
    entry: "consumer.main"
    toolchain: "$toolchain"
    caps: [.Stdio, .Fs, .Env]
    ffi: Ffi { symbols: ["consumer_shout"] }
    deps: [
        Dep { name: "chdb", source: .Git { url: "$url", tag: "v0.0.0", path: "chdb" }, allow_ffi: true },
        Dep { name: "chdb.arrow", source: .Git { url: "$url", tag: "v0.0.0", path: "chdb/arrow" }, allow_ffi: true },
        Dep { name: "chdb.session", source: .Git { url: "$url", tag: "v0.0.0", path: "chdb/session" }, allow_ffi: true, caps: [.Fs, .Env] },
        Dep { name: "chdb.udf", source: .Git { url: "$url", tag: "v0.0.0", path: "chdb/udf" }, allow_ffi: true, allow_callbacks: ["chdb_udf_release_schema", "chdb_udf_release_array"] },
    ]
}
PACKAGE

cd "$work/consumer"
# The fetched packages name each other as siblings in a local repository.
export BLOOD_PKG_ALLOW_LOCAL=1
blood pkg lock > lock.log 2>&1 || { cat lock.log; echo "FAIL: the dependencies could not be locked"; exit 1; }
blood check > check.log 2>&1 || { cat check.log; echo "FAIL: the consumer does not type-check"; exit 1; }
blood build consumer.main -o "$work/consumer.bin" > build.log 2>&1 || { cat build.log; echo "FAIL: the consumer does not build"; exit 1; }
got=$("$work/consumer.bin" 2>&1) || { echo "$got"; echo "FAIL: the consumer exited with an error"; exit 1; }
want="0=0! 1=1! 2=2! arrow=5 host=60"
if [ "$got" != "$want" ]; then
    echo "FAIL: the consumer printed: $got"
    echo "      expected:             $want"
    exit 1
fi
echo "ok    fetched as dependencies: $got"

# The approvals are needed: without them the lock is refused.
sed -i.bak 's/, allow_callbacks: \[[^]]*\]//' package.blood
if blood pkg lock > lock2.log 2>&1; then
    echo "FAIL: chdb.udf was accepted without allow_callbacks"
    exit 1
fi
grep -q "requires allow_callbacks" lock2.log || { cat lock2.log; echo "FAIL: refused, but not for the missing allow_callbacks"; exit 1; }
echo "ok    chdb.udf without allow_callbacks is refused"
