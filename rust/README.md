# DBD::FirebirdRust: a prototype on rsfbclient

The first item of section 11 of the [road map](../ROADMAP.md): attachments,
transactions, statements and BLOBs through
[rsfbclient](https://github.com/fernandobatels/rsfbclient), the Firebird
client written in Rust, in its pure-Rust mode. It speaks the wire protocol
itself (SRP authentication and wire encryption included), so it needs no
Firebird client library. Perl calls it through a small library with a C ABI
and [FFI::Platypus](https://metacpan.org/pod/FFI::Platypus).

It is a prototype: it is not built or installed with DBD::Firebird
(`MANIFEST.SKIP` leaves `rust/` out of the distribution).

## Building and testing

    cd rust
    cargo build --release
    FIREBIRD_DATABASE=localhost:/path/test.fdb prove -I lib -I ../lib t/

Cargo fetches rsfbclient 0.31 and its dependencies (81 crates; `Cargo.lock`
pins them). The build takes about 20 s once they are fetched.
`DBD::FirebirdRust` loads `target/release/libfbrust.so`, or the library that
`DBD_FIREBIRD_RUST_LIB` names. The database is reached over TCP: `db=` takes
`host[/port]:path`, and the host is `localhost` when none is given.

## What it does

- `src/lib.rs`: the C ABI. The attachment and the statement are boxed Rust
  values, given to Perl as pointers. The parameters come in one buffer, and
  each row goes back in one buffer: a NULL flag for each value, then each
  value as a 32-bit length and its bytes. The values are text, made in
  Rust: numbers, scaled NUMERICs, INT128, dates as ISO 8601, BOOLEAN as 1 or
  0, and BLOBs read whole. A text parameter is converted by the server; BLOB
  and BOOLEAN parameters go as they are. An error keeps its message and its
  SQLCODE for the thread.
- `lib/DBD/FirebirdRust.pm`: the DBI driver, in Perl. It reads the DSN and
  the connection attributes of DBD::Firebird. It has AutoCommit, commit and
  rollback, `prepare`, `execute` with parameters, `fetch`, `rows`,
  ChopBlanks, `ib_enable_utf8` and RETURNING. One row is one FFI call and
  one `unpack`.
- `t/01-basic.t`: 28 tests. They pass on Firebird 3.0, 4.0 and 5.0. On 6.0
  (snapshot) the rows with short text columns fail (see below) and are
  marked TODO.

Not there: the catalog, info and `fb_*` methods, the date formats, events,
services, arrays, batches, scrollable cursors, and a connection through
`libfbclient` (rsfbclient's native mode).

## Speed

The same work through four drivers, on Firebird 5.0 over TCP on one
machine (Perl 5.40). The drivers take turns in each round, and the table
shows the best of 5 rounds, in seconds:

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
- Fetching is slower than XS and the C++ driver: rsfbclient makes a Rust
  value for each column (`SqlType`, a `String` for text), the library turns
  it into text, and Perl unpacks the row. rsfbclient's raw batch fetch
  (`fetch_batch_raw`) would skip the first step.
- BLOBs are about as fast as through FFI and the C++ driver, and faster
  than XS.

## Code size

|                         | XS (ISC API) | DBD::FirebirdRust |
|-------------------------|--------------|-------------------|
| C or Rust of the driver | 9992 lines (`dbdimp.c`, `dbdimp.h`, `Firebird.xs`) | 544 lines (`src/lib.rs`) |
| Perl of the driver      | 1717 lines (`Firebird.pm`) | 396 lines, and 31 of POD |
| library                 | `libfbclient` (3 MB) | rsfbclient: 20782 lines of Rust (core and pure-Rust client), linked in |
| shared object           | 204 kB, and `libfbclient` | 849 kB (stripped), and nothing else |

## What it shows

- The pure-Rust client works with Firebird 3.0 to 5.0 as the server sets
  them up, SRP and wire encryption included. A driver on it needs no
  Firebird installed on the client, like DBD::FirebirdPP, but with the speed
  of compiled code.
- rsfbclient's `FirebirdClient` traits are enough for a driver: explicit
  handles for attachments, transactions and statements, descriptions of
  parameters and columns, and execute2 for RETURNING.
- On Firebird 6.0, rsfbclient declares the text columns of a row as
  `blr_varying` without a character set. Firebird 6.0 reads that length in
  characters of the connection's character set, a quarter of it with UTF8,
  so a CHAR(5) gets room for one character, and the fetch fails with a
  string truncation. DBD::FirebirdPP declares `blr_varying2` with the
  column's character set. The fix belongs in rsfbclient.
- DBI clears a handle's error at each method call: a driver that calls
  `finish` after it has set an error loses it. The error goes after.
- A prepared statement keeps its table in use: DROP TABLE fails until the
  statement is freed.
- Shipping it would need a Rust toolchain at install time, or prebuilt
  libraries for each platform (item 2 of section 11), and the Perl side
  of `DBD::Firebird::Driver`, as DBD::FirebirdCpp has it.
