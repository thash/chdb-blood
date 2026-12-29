#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
#
# Checks that every program in cases/ is refused by the Blood compiler, and
# refused for the reason the program's "// expect:" line names.
#
# The safe API rests on the compiler refusing certain programs: one that
# forgets to close a result, closes it twice, reads it after closing it, or
# builds a handle out of a number. `blood test` can only run programs that
# compile, so it cannot show that. This script does, and is worth running
# again after every change of the Blood version, since the diagnostics of a
# pre-alpha compiler may change.
#
# Usage: compile_fail/run.sh        (needs `blood` on PATH)
set -u

here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
work=$(mktemp -d "${TMPDIR:-/tmp}/chdb-compile-fail.XXXXXX") || exit 2

# A scratch workspace: the packages under test without their own tests, and
# one package that holds the case being checked.
copy_package() {
    mkdir -p "$work/$1"
    for f in "$root/$1"/*.blood; do
        case "$f" in
            *_tests.blood) ;;
            *) cp "$f" "$work/$1/" ;;
        esac
    done
}
copy_package chdb
copy_package chdb/arrow
copy_package chdb/session
copy_package chdb/udf
cp "$root/package.lock" "$work/"
toolchain=$(sed -n 's/.*toolchain: *"\([^"]*\)".*/\1/p' "$root/workspace.blood")
cat > "$work/workspace.blood" <<WORKSPACE
Workspace {
    members: ["chdb", "chdb/arrow", "chdb/session", "chdb/udf", "case"]
    toolchain: "$toolchain"
}
WORKSPACE
mkdir -p "$work/case"
cat > "$work/case/package.blood" <<PACKAGE
Package {
    name: "misuse"
    version: "0.0.0"
    entry: "misuse.main"
    caps: [.Scheduler, .Fs, .Env]
    deps: [
        Dep { name: "chdb", allow_ffi: true },
        Dep { name: "chdb.arrow", allow_ffi: true },
        Dep { name: "chdb.session", allow_ffi: true, caps: [.Fs, .Env] },
        Dep { name: "chdb.udf", allow_ffi: true },
        Dep { name: "arrow", source: .Blood },
    ]
}
PACKAGE

failed=0
for case in "$here"/cases/*.blood; do
    name=$(basename "$case" .blood)
    expect=$(sed -n 's|^// expect: ||p' "$case" | head -1)
    cp "$case" "$work/case/main.blood"
    out=$(cd "$work" && blood check 2>&1)
    if [ "$expect" = "ok" ]; then
        if printf '%s\n' "$out" | grep -q '^ok: check'; then
            echo "ok    $name: accepted, as a correct program must be"
        else
            echo "FAIL  $name: a correct program was refused"
            printf '%s\n' "$out" | head -8
            failed=1
        fi
    elif printf '%s\n' "$out" | grep -q '^ok: check'; then
        echo "FAIL  $name: accepted, expected $expect"
        failed=1
    else
        # Every reason the compiler gave, once each. Exactly the expected one
        # has to be there: a case that is also refused for something else
        # (a typo, a renamed function) would otherwise pass for the wrong reason.
        reasons=$(printf '%s\n' "$out" | sed -n 's/.*rejected \([a-z_]*\):.*/\1/p' | sort -u | tr '\n' ' ')
        if [ "$reasons" = "$expect " ]; then
            echo "ok    $name: refused ($expect)"
        else
            echo "FAIL  $name: expected $expect, refused as: $reasons"
            printf '%s\n' "$out" | grep rejected | head -3 | cut -c1-240
            failed=1
        fi
    fi
done

rm -r "$work"
exit $failed
