# chdb-blood

Bindings to [chDB](https://clickhouse.com/docs/chdb/install/c), the in-process
ClickHouse engine, for the [Blood](https://github.com/anomalyco/blood)
programming language.

A Blood program links `libchdb` and runs ClickHouse SQL inside its own
process. Every chDB handle is a value the compiler requires to be closed
exactly once, and results are copied into memory Blood owns, so no pointer
into chDB's memory reaches the caller.

**Pre-alpha.** Blood is a pre-alpha language and this package follows it.
Expect the API to change.

## Tested with

| | Version |
|---|---|
| Blood | 0.0.25 (pinned in `workspace.blood`) |
| chDB (`libchdb`) | 26.12.0, ClickHouse engine 26.12.1.1 |
| OS | Ubuntu 24.04, x86-64, glibc 2.39 |

Nothing else has been tried, including macOS and Linux on ARM64. Windows and
WebAssembly are not supported.

## What it covers

| Area | What you get |
|---|---|
| Databases | In memory or on disk, read-only, several connections; a temporary one that removes itself (`chdb.session`) |
| Queries | Output in any ClickHouse format; named parameters; statistics |
| Typed results | Typed columns (`Table`) or structs with `@derive(chdb.Row)`, including `Nullable`, `Decimal`, dates and times, `Array`, `Tuple`, `Map` |
| Streaming | Query output in chunks; rows pushed into an `INSERT` in pieces |
| Host data | Blood values registered as a table (`HostTable`) |
| Arrow | Record batches as results, as `INSERT` input and as a temporary table (`chdb.arrow`) |
| Functions | ClickHouse scalar functions written in Blood (`chdb.udf`) |
| Connection state | Settings and stored parameters, without SQL |
| Tasks | Use from several tasks; stopping a running query (`Interrupter`) |
| Administration | Backup, restore, classifying a statement; versions, signal handlers, shutdown |

The doc comments in `chdb/*.blood` are the reference; `chdb/lib.blood` lists
which file has what.

## Installation

Install Blood 0.0.25, then `libchdb`. The library is not in this repository;
the chDB project licenses it under the Apache License 2.0. The package links
it from `/usr/local/lib`:

```sh
TAG=v26.12.0
BASE=https://github.com/chdb-io/chdb-core/releases/download/${TAG}
curl -sSLO ${BASE}/linux-x86_64-libchdb.tar.gz
curl -sSLO ${BASE}/SHA256SUMS
sha256sum -c --ignore-missing SHA256SUMS
tar xzf linux-x86_64-libchdb.tar.gz
sudo cp libchdb.so /usr/local/lib/
sudo cp chdb.h /usr/local/include/
sudo ldconfig
```

To link statically, put `libchdb.a` (from
`linux-x86_64-libchdb-static.tar.gz`) there without `libchdb.so`; the linker
takes the shared library when both are present.

Then depend on the packages you need and run `blood pkg lock`:

```blood
deps: [
    Dep { name: "chdb", source: .Git { url: "https://github.com/thash/chdb-blood", tag: "v0.1.0", path: "chdb" }, allow_ffi: true },
    // Only for Arrow record batches:
    Dep { name: "chdb.arrow", source: .Git { url: "https://github.com/thash/chdb-blood", tag: "v0.1.0", path: "chdb/arrow" }, allow_ffi: true },
    // Only for databases in a temporary directory:
    Dep { name: "chdb.session", source: .Git { url: "https://github.com/thash/chdb-blood", tag: "v0.1.0", path: "chdb/session" }, allow_ffi: true,
          caps: [.Fs, .Env] },
    // Only for scalar functions written in Blood:
    Dep { name: "chdb.udf", source: .Git { url: "https://github.com/thash/chdb-blood", tag: "v0.1.0", path: "chdb/udf" }, allow_ffi: true,
          allow_callbacks: ["chdb_udf_release_schema", "chdb_udf_release_array"] },
]
```

`allow_ffi` consents to linking a C library. `caps` lets `chdb.session` create
and remove its directory. `allow_callbacks` approves the two C functions
`chdb.udf` defines for chDB to call.

## Example

```blood
namespace hello

fn run() needs { chdb.Sys, std.sys.Stdio } fails { chdb.Error, std.Malformed, std.sys.IoError } {
    let db = chdb.Database.open_memory()?
    defer chdb.Database.close(move db)
    let conn = db.connect()?
    defer chdb.Connection.close(move conn)

    let csv = conn.query_str("SELECT 1 AS one, 'こんにちは' AS greeting", .CSVWithNames)?
    std.sys.Stdio.write_out(csv)?
}

pub fn main() -> u8 needs { std.sys.Stdio } {
    provide { chdb.Sys } {
        let code: u8 = try { run()?; 0 } catch {
            chdb.Error { message, .. } => { std.sys.Stdio.eprintln("hello: $message"); 1 }
            std.Malformed { .. } => { std.sys.Stdio.eprintln("hello: the output is not valid UTF-8"); 1 }
            std.sys.IoError { .. } => 1
        }
        // After everything is closed: stops the engine and joins its threads.
        let _ = chdb.shutdown()
        code
    }
}
```

Rows as structs, with a value bound as a parameter:

```blood
@derive(chdb.Row)
struct City {
    name: str
    population: u64
    area: Option<f64>
}

let cities = conn.query_as_with_params<City>(
    "SELECT name, population, area FROM cities WHERE country = {country:String}",
    [chdb.Param.of("country", country)])?
```

`examples/` has more: `select1` (the raw C declarations, without the safe
layer), `hello`, `query` (streams the output of any statement), `ledger`
(totals a CSV by month and category, with amounts as `Decimal`) and `udf` (a
scalar function in Blood). Build one with `blood build hello.main -o hello`.
`c/select1.c` is `select1` in C, for checking the library without Blood:
`cc -o select1 c/select1.c -lchdb && ./select1` prints 1.

## How misuse is caught

chDB's handles are `linear` values. The compiler refuses a program that
forgets to close one, closes it twice, uses it after closing, or closes a
connection while a stream or an insert on it is open. A handle belongs to one
task at a time: a connection moves to another task through a channel, and
only an `Interrupter` is shared. `compile_fail/run.sh` checks this with 29
programs that must not compile and one that must.

## Known limitations

- Pinned to Blood 0.0.25 and chDB 26.12.0, tested on Linux x86-64 only, and
  `libchdb` has to be in `/usr/local/lib`.
- Everything is copied: results out of chDB, host tables and Arrow tables into
  it. Blood has no safe way to hold a pointer into chDB's memory or to lend
  it memory, so there is no zero-copy path, and Arrow data crosses as IPC
  bytes.
- `decimal.Decimal` holds 96 bits. A value that needs more is an error, not
  rounded.
- `chdb.arrow` reads what Blood's `arrow` package has: no `Map`, 256-bit
  `Decimal` or `Interval`.
- Scalar functions return flat values (return other types as text, which chDB
  casts), each needs a short hand-written entry point, and argument types are
  declared without `LowCardinality`.
- A directory database can be open in one process at a time (a chDB rule),
  and a session has one connection.
- chDB's "durable" databases are not implemented.
- chDB 26.12.0 behaviour that surprised during testing is noted in the doc
  comments where it matters.

## Development

```sh
blood check
blood lint
blood test                  # also --release and --asan
compile_fail/run.sh         # programs that must be refused
fetched/run.sh              # the packages, fetched from Git by an outside program
tools/check_bindings.sh     # C declarations against chdb.h; needs blood-bindgen
TSAN_OPTIONS="detect_deadlocks=0 suppressions=$PWD/tools/tsan.supp" blood test --tsan
```

The tests run against the real `libchdb`. The sanitizers need clang's
compiler-rt (`libclang-rt-18-dev` on Ubuntu 24.04). `libchdb` is not built for
ThreadSanitizer, hence the options above; the 8 tests that need nothing from
the host still fail there, because `blood test` does not pass the environment
on to them. [blood-bindgen](https://github.com/DiegoCraft26/blood-bindgen) is
a third-party tool used only by `tools/check_bindings.sh`; set `BLOOD_BINDGEN`
if it is not on `PATH`.

## License

Apache License 2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE). Copyright
2026 Takuya Hashimoto.

Used but not contained here: Blood's standard library and its packages
`decimal`, `arrow` and `lz4` (MIT License, Copyright (c) 2026 Anomaly),
fetched at the versions in `package.lock`, and `libchdb` (Apache License 2.0,
Copyright 2023 chDB, Inc.). `chdb/derive.blood` follows the way the `sql`
package of the Blood repository (MIT License) writes its deriver; no code was
copied from it or from other chDB bindings.
