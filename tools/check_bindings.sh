#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
#
# Compares the hand-written C declarations in chdb/sys.blood and
# chdb/udf/udf.blood with the C headers they bind, using blood-bindgen
# (https://github.com/DiegoCraft26/blood-bindgen, third-party, MIT).
#
# The declarations are written by hand, from chdb.h, because that keeps the
# reason for each choice next to it (why a pointer is an Option, why a string
# crosses with its length). The price of writing them by hand is that a wrong
# argument type is undefined behaviour at run time and not a compile error,
# so they are checked against the header mechanically. Run this after
# changing a declaration and after installing another version of libchdb.
# blood-bindgen is only needed for this check, never to build or use the
# packages.
#
# Usage: tools/check_bindings.sh
#   BLOOD_BINDGEN  the blood-bindgen executable   (default: blood-bindgen on PATH)
#   CHDB_H         the installed chdb.h           (default: /usr/local/include/chdb.h)
# Exit status: 0 if every compared declaration agrees, 1 if one disagrees or
# the tool gave no report for a header, 2 if the tool or chdb.h is missing.
set -u

here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
bindgen=${BLOOD_BINDGEN:-blood-bindgen}
chdb_h=${CHDB_H:-/usr/local/include/chdb.h}
cd "$root" || exit 2

# Without the tool or the header there is nothing to compare. Stopping here
# with its own status keeps "could not check" apart from "checked and found a
# disagreement", which a caller such as CI should not treat alike.
if ! command -v "$bindgen" >/dev/null 2>&1; then
    echo "check_bindings: '$bindgen' not found; set BLOOD_BINDGEN to the blood-bindgen executable" >&2
    exit 2
fi
if [ ! -r "$chdb_h" ]; then
    echo "check_bindings: cannot read '$chdb_h'; set CHDB_H to the installed chdb.h" >&2
    exit 2
fi

# Prints one line per header: how many declarations agree, disagree, or could
# not be compared, and every disagreement in full. With a list of symbols as
# the second argument, only those are counted: the libc headers declare
# thousands of functions this project does not bind.
summarize() {
    python3 -I -c '
import json, sys
label = sys.argv[1]
text = sys.stdin.read()
try:
    report = json.loads(text)
except ValueError:
    # The tool answered with something other than its report (a usage error,
    # a header it could not parse). Silence is not agreement, so this fails
    # the check and shows what the tool said.
    print(f"{label}: no report from blood-bindgen:")
    for line in text.splitlines()[:10]:
        print("  " + line)
    sys.exit(1)
wanted = set(sys.argv[2].split(",")) if len(sys.argv) > 2 else None
def counted(entry):
    return wanted is None or "struct" in entry or entry.get("symbol") in wanted
correct = [e for e in report.get("correct", []) if counted(e)]
incorrect = [e for e in report.get("incorrect", []) if counted(e)]
unchecked = [e for e in report.get("unchecked", []) if wanted is None or e.get("symbol") in wanted]
print(f"{label}: {len(correct)} agree, {len(incorrect)} disagree, {len(unchecked)} not compared")
for entry in incorrect:
    print("  DISAGREES:", json.dumps(entry))
sys.exit(1 if incorrect else 0)
' "$@"
}

failed=0
# chdb.h. Its option structs do not have names the tool would pair with the
# Blood ones by itself, so the pairs are stated. What is "not compared" here
# are the libc functions, which the next lines cover, and the two Arrow
# structs, which chdb.h does not define.
"$bindgen" check "$chdb_h" chdb \
    --struct RawOpenOptions=chdb_open_options \
    --struct RawConnectOptions=chdb_connect_options \
    --struct RawQueryAnalysis=chdb_query_analysis_v1 \
    --struct RawScalarOptions=chdb_scalar_function_options \
    --struct RawColumnSource=chdb_column_source 2>&1 | summarize "chdb.h" || failed=1
# The raw example declares the few functions it uses by itself.
"$bindgen" check "$chdb_h" examples/select1 2>&1 | summarize "chdb.h (examples/select1)" || failed=1
# The Arrow structs, against the layout the Arrow specification gives.
"$bindgen" check "$here/arrow_abi.h" chdb \
    --struct RawArrowSchema=ArrowSchema --struct RawArrowArray=ArrowArray \
    --struct SchemaFields=ArrowSchema --struct ArrayFields=ArrowArray 2>&1 | summarize "Arrow C Data Interface" "none" || failed=1
# libc. memcpy is bound several times, once per pair of Blood types it copies
# between; the bindings whose buffer is a slice of 64-bit words cannot be
# compared with `void *` and are reported as not compared.
"$bindgen" check /usr/include/string.h chdb 2>&1 | summarize "string.h" "memcpy,strlen" || failed=1
"$bindgen" check /usr/include/stdlib.h chdb 2>&1 | summarize "stdlib.h" "malloc,free" || failed=1
"$bindgen" check /usr/include/unistd.h chdb 2>&1 | summarize "unistd.h" "usleep" || failed=1
exit $failed
