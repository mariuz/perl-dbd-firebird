# DBD::FirebirdRust: a driver on rsfbclient

Section 11 of the [road map](../ROADMAP.md): `DBD::FirebirdRust`
(`dbi:FirebirdRust:`), a DBI driver on
[rsfbclient](https://github.com/fernandobatels/rsfbclient), the Firebird
client written in Rust, in its pure-Rust mode. It speaks the wire protocol
itself (SRP authentication and wire encryption included), so it needs no
Firebird client library. Perl calls it through a small library with a C ABI
and [FFI::Platypus](https://metacpan.org/pod/FFI::Platypus).

## Building

`perl Makefile.PL` of DBD::Firebird builds it too when:

- the system is Linux, a BSD or macOS;
- FFI::Platypus 2.00 or later is installed;
- `cargo` is found (`$CARGO`, or in the `PATH`), and it can fetch the crates
  of `Cargo.lock` (or has them already).

Otherwise it says why and leaves it out; `perl Makefile.PL --no-rust` or
`DBD_FIREBIRD_NO_RUST=1` leave it out too. `make` runs
`cargo build --release --locked` (about a minute the first time) and puts
the library next to the module, in `auto/DBD/FirebirdRust`.

### Prebuilt library

The [releases](https://github.com/mariuz/perl-dbd-firebird/releases) after
1.86 have the library already built, for those without a Rust toolchain:

| File                                    | For                              |
|-----------------------------------------|----------------------------------|
| `libfbrust-VERSION-linux-x86_64.tar.gz`  | Linux on x86-64, glibc 2.17 or later |
| `libfbrust-VERSION-linux-aarch64.tar.gz` | Linux on ARM64, glibc 2.17 or later  |
| `libfbrust-VERSION-macos-universal.tar.gz` | macOS 11 or later, both processors |

Unpack the one of the same version as the distribution (`sha256sum -c` with
its `.sha256` checks the download), and give it to `Makefile.PL`:

    perl Makefile.PL --rust-lib=/path/to/libfbrust.so

FFI::Platypus is still needed, cargo is not. With `--pp` (or `--ffi`) too, only
the drivers without a C compiler are installed: `DBD::FirebirdPP` and
`DBD::FirebirdRust` need neither a compiler nor the Firebird client library.
With cpanm: `cpanm --configure-args="--pp --rust-lib=/path/to/libfbrust.so"
DBD::Firebird`.

`Makefile.PL` downloads nothing itself, and refuses a library that does not
load or was built for another release. `.github/scripts/build-rust-lib.sh`
builds the files (the release workflow runs it); `LICENSES` in them has the
licenses of the crates. There is none for musl (Alpine) or the BSDs: cargo
builds it there.

`rsfbclient-rust` is in `vendor/`, with the changes the driver needs (see
[vendor/README.md](vendor/README.md)); the other crates (101 in all, with
`rsfbclient-core`) come from crates.io, as `Cargo.lock` pins them.

## Testing

    DBD_FIREBIRD_TEST_RUST=1 make test

runs the tests of DBD::Firebird through it, and `t/rust-basic.t` tests it
on its own. `DBD_FIREBIRD_RUST_LIB` names a library to load in place of the
installed one (such as `rust/target/release/libfbrust.so`). It passes them
on Firebird 3.0, 4.0, 5.0 and 6.0 (snapshot); the tests of what it does not
have yet are skipped.

## How it works

- `src/lib.rs`: the C ABI. The attachment, the transaction and the statement
  are Rust values, given to Perl as pointers. The DPB and the TPB are those
  of the Perl side, the info calls give the server's answer as it is, and an
  error keeps its SQLCODE, SQLSTATE and the status vector. The parameters
  come in one buffer, and each row goes back in one buffer: a NULL flag for
  each value, then each value as a 32-bit length and its bytes, in the shape
  the C++ driver gives them to Perl.
- `lib/DBD/FirebirdRust.pm`: the DBI driver. It is the Perl of
  `DBD::Firebird::Driver`, the same as DBD::FirebirdCpp's: the DSN, the
  attributes, the catalog, info and `fb_*` methods, the date formats,
  ChopBlanks, LongReadLen and UTF-8. The text of an error is made from its
  status vector as DBD::FirebirdPP makes it, so it is the text of the client
  library.
- Events: the event handles are DBD::FirebirdPP's (`DBD::FirebirdPP::Event`).
  The library asks the server for the connection of the events and registers
  for them; Perl opens and reads that connection, so that a callback runs
  from its signal (SIGIO), between two operations of Perl.
- The services API: `DBD::Firebird::Service`, as for the other drivers. The
  library attaches to the service manager, starts an action and gives the
  replies to the queries as they are.
- Streamed BLOBs (`fb_blob_stream`, `fb_blob_create`): the library gives and
  takes the id of a BLOB in place of its contents, and passes the calls that
  open, read, write and close it to the server.
- ARRAY columns, as nested array references: Perl makes the slice
  description, as for the other drivers; the library passes it on and gives
  the elements as they come from the server.
- The schemas of the columns (`fb_schema`, Firebird 6.0).
- `vendor/rsfbclient-rust`: rsfbclient's wire client, with raw DPB and TPB,
  info calls, cursor names, two-phase commit, statement timeouts,
  scrollable cursors, batches, events, BLOBs piece by piece, arrays and the fixes for Firebird 6.0.

Not there yet: the embedded engine, Windows, and a connection through
`libfbclient` (rsfbclient's native mode).

## Speed

The same work through four drivers, measured on the prototype, on
Firebird 5.0 over TCP on one machine (Perl 5.40). The drivers take turns in
each round, and the table shows the best of 5 rounds, in seconds:

|                                       | XS    | Cpp   | FFI   | Rust  |
|---------------------------------------|-------|-------|-------|-------|
| 50 connects                           | 0.274 | 0.269 | 0.283 | 0.449 |
| 20000 inserts (5 columns, prepared)   | 3.415 | 3.553 | 5.031 | 4.553 |
| fetch 20000 rows (5 columns)          | 0.114 | 0.284 | 0.443 | 0.364 |
| 1000 prepare + execute                | 2.094 | 2.324 | 2.446 | 2.694 |
| 100 BLOBs of 100 kB, written and read | 2.276 | 1.934 | 1.762 | 1.896 |

- A connection takes 3.5 ms more: the SRP handshake and the key of the wire
  encryption are computed in Rust, where the other drivers use
  `libfbclient`.
- An insert is one FFI call with one buffer of parameters; it is faster
  than DBD::FirebirdFFI, slower than XS.
- `execute_array` sends the rows in batches (Firebird 4.0 or later): 20000
  inserts of 5 columns take 0.41 s, and 3.60 s one by one (measured later,
  best of 3 rounds).
- Fetching is slower than XS and the C++ driver: rsfbclient makes a Rust
  value for each column, the library turns it into bytes, and Perl unpacks
  the row.
- BLOBs are about as fast as through FFI and the C++ driver, and faster
  than XS.

## Code size

|                         | XS (ISC API) | DBD::FirebirdRust |
|-------------------------|--------------|-------------------|
| C or Rust of the driver | 9992 lines (`dbdimp.c`, `dbdimp.h`, `Firebird.xs`) | 671 lines (`src/lib.rs`) |
| Perl of the driver      | 1717 lines (`Firebird.pm`) | 1233 lines (most of it the shared Perl side, generated from DBD::FirebirdCpp's), and 43 of POD |
| library                 | `libfbclient` (3 MB) | rsfbclient: 12960 lines of Rust (the wire client) and `rsfbclient-core`, linked in |
| shared object           | 204 kB, and `libfbclient` | 860 kB (stripped), and nothing else |

## What it showed

- The pure-Rust client works with Firebird 3.0 to 6.0 as the server sets
  them up, SRP and wire encryption included. A driver on it needs no
  Firebird installed on the client, like DBD::FirebirdPP, with the speed of
  compiled code.
- Firebird 6.0 reads the length of a text without a character set in
  characters of the connection's: rsfbclient declared the text columns of
  a row that way (a CHAR(5) had room for one character on UTF8), and its
  text parameters as `blr_text` (a CHAR: a value too long was cut, not
  refused). Both are fixed in `vendor/`, as the client library does it.
- A program's signals (SIGIO for the events of DBD::FirebirdPP, SIGALRM)
  interrupt a read from the socket; rsfbclient gave up there. It reads
  again now, as the client library does.
- A forked child must not detach the parent's connection: the driver frees
  its handles only in the process that made them. The same goes for a new
  thread, which has copies of them.
