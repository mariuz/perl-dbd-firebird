# DBD::Firebird roadmap

What Firebird 3, 4, 5 and 6 offer that DBD::Firebird does not support yet,
in the order we plan to work on it. Items are checked off with the release
that ships them. Suggestions and pull requests are welcome:
<https://github.com/mariuz/perl-dbd-firebird/issues>.

Legend: **[x]** done, **[ ]** to do. *FBn* = first Firebird version with the feature.

Most SQL-level features (window functions, `MERGE`, `RETURNING`, packages,
`SKIP LOCKED`, partial indexes, ...) need nothing from the driver: they are
plain SQL and already work. This list is about what the *driver* has to do.

## 1. Data types

- [x] **BOOLEAN** *(FB3)*, 1.35
- [x] **TIMESTAMP / TIME WITH TIME ZONE** *(FB4)*, 1.40
- [x] **INT128**, **NUMERIC / DECIMAL with precision 19..38** and
      **DECFLOAT(16) / DECFLOAT(34)** *(FB4)*, 1.42: fetched as exact decimal
      strings; strings, numbers and `Math::BigInt` / `Math::BigFloat` objects
      can be bound. Before this, fetching them returned `** unknown **` and
      binding failed.
- [x] `type_info` lists BIGINT, INT128 and DECFLOAT, 1.42
- [x] Optional native objects: `$dbh->{fb_bignum} = 1` returns
      `Math::BigInt` / `Math::BigFloat` objects instead of strings, 1.43
- [x] `type_info`: NUMERIC/DECIMAL precision is 38 on FB4+ (was 18), 1.43
- [x] Arrays (`SQL_ARRAY`): read and written as nested Perl arrays, 1.63

## 2. Statement metadata and DBI conformance

- [x] `PRECISION` returns the byte length and `SCALE` is negative
      (Firebird's `sqlscale`); DBI expects digits and a non-negative scale.
      Opt-in switch `fb_dbi_metadata => 1` (also standard `TYPE` codes for
      NUMERIC/DECIMAL, date/time and BLOB), 1.45
- [ ] Make `fb_dbi_metadata` the default in a future major version
- [x] Declared precision of NUMERIC/DECIMAL columns with `fb_dbi_metadata`,
      looked up in `RDB$FIELDS.RDB$FIELD_PRECISION` for table, view and
      procedure columns (expressions still report the storage maximum), 1.46
- [x] `NUM_OF_FIELDS`, `NAME`, `TYPE`, `PRECISION`, `SCALE`, `NULLABLE`
      available right after `prepare`, not only after `execute`, 1.44
- [x] `column_info`, `foreign_key_info`, `statistics_info`, 1.47
- [x] `last_insert_id` for identity columns *(FB3)*, from `INSERT ... RETURNING`;
      opt-in `fb_auto_returning` adds the `RETURNING` to plain INSERTs, 1.48
- [x] Column, alias and table names longer than 31 bytes *(FB4: 63
      characters)*: the XSQLDA truncates them, so the server is asked with
      `isc_dsql_sql_info`, 1.62

## 3. Connection options (DPB)

DSN parameters or `connect` attributes passed on in the DPB, 1.49:

- [x] `fb_session_time_zone` → `isc_dpb_session_time_zone` *(FB4)*
- [x] `fb_set_bind` → `isc_dpb_set_bind` (e.g. `INT128 TO VARCHAR`) *(FB4)*
- [x] `fb_decfloat_round` / `fb_decfloat_traps` *(FB4)*
- [x] `fb_parallel_workers` → `isc_dpb_parallel_workers` *(FB5)*
- [x] `fb_config` → `isc_dpb_config`: per-connection `firebird.conf`
      settings such as `WireCrypt`, `WireCompression`, `AuthClient` *(FB3)*
- [x] `fb_max_inline_blob_size` → `isc_dpb_max_inline_blob_size` *(FB5)*
- [x] `fb_search_path` → `isc_dpb_search_path` *(FB6)*

## 4. Statement and connection control

- [x] Statement timeout: `$sth->{fb_timeout}` via `fb_dsql_set_timeout` *(FB4)*,
      with `$dbh->{fb_timeout}` as the default, 1.50
- [x] Cancel a running statement from another thread / signal handler:
      `$sth->cancel` and `$dbh->func('fb_cancel')` via `fb_cancel_operation`
      *(FB2.5+)*, 1.52
- [x] Cheaper `ping` with `fb_ping` *(FB2.5+)* instead of a database info
      request; a failed `ping` no longer dies under `RaiseError`, 1.53
- [x] `fb_database_info` / `fb_tx_info`: new items such as `fb_info_wire_crypt`,
      `fb_info_creation_timestamp_tz` *(FB4)*, statement info
      `isc_info_sql_stmt_timeout_*`, `isc_info_sql_exec_path_blr_text`
      (`$sth->func('fb_statement_info')`, detailed `fb_plan`), 1.54
- [x] Streaming BLOB read/write (chunked, without holding the whole BLOB in
      memory): `fb_blob_stream` fetches `DBD::Firebird::Blob` readers,
      `$dbh->func('fb_blob_create')` makes writers bound as parameters, 1.55
- [x] Multi-row `RETURNING` from `INSERT/UPDATE/DELETE/MERGE` *(FB5)*:
      fetched through a cursor, `execute`/`do` return the rows changed,
      `last_insert_id` from the last row; a one-row `RETURNING` that changed
      nothing returns no row (not one of NULLs), 1.56

## 5. Firebird 6

- [x] Test against Firebird 6 snapshots in CI, 1.42
- [x] Binding a date / time zone value as text no longer marks the parameter
      with character set 119, which FB6 rejects
      ("Implementation of text subtype 119 not located"), 1.42
- [x] **SQL schemas** in the catalog methods: `table_info`, `tables`,
      `primary_key_info`, `column_info`, `foreign_key_info` and
      `statistics_info` report `TABLE_SCHEM` (`RDB$SCHEMA_NAME`) and take
      a schema; `tables` returns schema-qualified, quoted names, 1.57
- [x] SQL schemas in statement metadata: `$sth->{fb_schema}` and
      `$sth->{fb_table}` (`isc_info_sql_relation_schema`), used by
      `last_insert_id`, `fb_auto_returning` and the declared-precision lookup
      when a table name exists in several schemas, 1.58
- [x] Search path connection option (section 3), 1.49

## 6. Services API (backup, restore, users, statistics)

`DBD::Firebird->service({ ... })` returns a `DBD::Firebird::Service`
connection, with:

- [x] backup / restore, with files on the server or streamed through a local
      file handle, including parallel workers *(FB5)*, 1.59
- [x] user management (`gsec`), 1.65
- [x] database statistics (`gstat`), online validation, sweep, shutdown /
      online, 1.60
- [x] repair (`gfix -validate`, `-mend` ...) and limbo transactions, with
      `fb_prepare_transaction` for a two-phase commit, 1.64
- [x] trace sessions, 1.61

## 7. Modern client API

The driver uses the legacy ISC API (`isc_dsql_*`, XSQLDA). The OO API
(`IMaster`, `IStatement`, `IMessageMetadata`, `IBatch`) is needed for:

- [x] scrollable cursors (`fb_scrollable`, `fb_scroll`; Firebird 5.0
      server), 1.68
- [x] batch execution (`IBatch`) for `execute_array` / `bind_param_array`
      *(FB4)*: one round trip for many rows, 1.69
- [x] a copy of `fb_c_api.h` in the distribution, for the kits without it
      (Windows, Firebird 4.0): both features with any Firebird 4.0+
      headers, 1.70

This is the largest item; it can be done step by step behind the current
interface.

## 8. Installation without a C compiler: pure-Perl driver (optional)

Today DBD::Firebird needs a C compiler, the Firebird client library and its
headers. A pure-Perl backend would let it install anywhere Perl runs:

- [x] Implement the Firebird wire protocol in Perl (protocol 13+, SRP
      authentication, wire encryption), the way
      [node-firebird](https://github.com/hgourvest/node-firebird) does for
      Node.js and `firebirdsql` does for Python and Go
- [x] Prototype of the backend `DBD::FirebirdPP` / `dbi:FirebirdPP:` with the
      same DSN attributes: queries, parameters, transactions, BLOBs,
      `RETURNING`, catalog methods, errors
- [x] The `ib_*` methods, `last_insert_id`, statement timeouts, the DBI
      metadata, creating databases: 1.80
- [x] ARRAY columns: 1.82
- [x] Streaming BLOBs (`fb_blob_stream`, `fb_blob_create`): 1.84
- [x] Scrollable cursors (`fb_scrollable`, `fb_scroll`): 1.85
- [x] `execute_array` in batches: 1.86
- [x] Events (`fb_init_event`, `fb_wait_event`, callbacks by `SIGIO`): 1.87
- [x] The services API (`DBD::FirebirdPP->service`): 1.87
- [x] zlib compression of the connection (`WireCompression` in `fb_config`): 1.87
- [x] `Makefile.PL`: when no compiler or client library is found, offer to
      install only the pure-Perl backend instead of failing: 1.81,
      `perl Makefile.PL --pp`
- [x] Run the existing test suite against both backends in CI: 1.80

## 9. FFI backend (optional)

A middle way between the XS driver and a pure-Perl one: call the Firebird
client library (`libfbclient` / `fbclient.dll`) at run time through
[FFI::Platypus](https://metacpan.org/pod/FFI::Platypus), so installing needs
the client library but no C compiler and no Firebird headers:

- [x] Prototype the core calls (attach, transactions, `isc_dsql_*`, BLOBs)
      with FFI::Platypus and measure the overhead against XS: 1.72,
      `DBD::FirebirdFFI` (`dbi:FirebirdFFI:`). `eg/ffi-bench.pl`, Firebird
      5 over TCP in Docker, 20,000 rows of 5 columns: INSERT and single-row
      SELECTs about as fast as XS (the network round trips dominate);
      fetching many rows about 2x the XS time (the values are decoded in
      Perl)
- [x] Ship it as an optional backend, `DBD::FirebirdFFI` /
      `dbi:FirebirdFFI:`, sharing the Perl side (attributes, catalog
      methods, `fb_*` methods) with the XS driver: 1.73,
      `DBD::Firebird::Common`
- [x] The services API: 1.74, `DBD::FirebirdFFI->service`
- [x] Streaming BLOBs (`fb_blob_stream`, `fb_blob_create`): 1.74
- [x] ARRAY columns: 1.75
- [x] Events: 1.76. A callback comes by a signal and runs in Perl's own
      thread; there are none on Windows, nor outside Linux with a threaded Perl
- [x] Reach the OO API (section 7) through its C interface (`IMaster`
      and friends as function tables), which FFI can call without C++:
      1.77, scrollable cursors
- [x] `execute_array` in batches (IBatch) through it: 1.78
- [x] `Makefile.PL`: when no compiler is found but the client library is,
      offer the FFI backend: 1.73, `perl Makefile.PL --ffi`
- [x] Run the existing test suite against the FFI backend in CI: 1.73,
      `DBD_FIREBIRD_TEST_FFI=1 make test`

## 10. fb-cpp backend (optional)

Build the driver on [fb-cpp](https://github.com/asfernandes/fb-cpp), a
modern C++ wrapper over the Firebird OO API, instead of the legacy ISC API
(Firebird 3.0+ only):

- [x] Prototype attach, transactions, statements and BLOBs through fb-cpp
      in C++ XS and compare speed and code size with the ISC code: in
      `cpp/` (not installed); the results are in `cpp/README.md`
- [x] Get the OO API features of section 7 (scrollable cursors, IBatch) and
      the newer types (INT128, DECFLOAT, time zones) with less hand-written
      conversion code: in the prototype, `cpp/README.md`
- [x] Ship it as an optional backend, e.g. `DBD::FirebirdCpp` /
      `dbi:FirebirdCpp:`, sharing the Perl side (attributes, catalog
      methods, `fb_*` methods) with the XS driver: `DBD::FirebirdCpp`, on
      `DBD::Firebird::Driver`, with fb-cpp in `cpp/fb-cpp`; not yet: events,
      services, arrays, streaming BLOBs; `DBD_FIREBIRD_TEST_CPP=1 make test`
- [x] `Makefile.PL`: build it only when a C++ compiler and fb-cpp are found:
      when a C++20 compiler compiles fb-cpp with the headers of Firebird 4.0
      or later (Linux, the BSDs, macOS); `--no-cpp` leaves it out
- [x] Run the existing test suite against the fb-cpp backend in CI:
      `DBD_FIREBIRD_TEST_CPP=1 make test`, with Firebird 4.0 and later

## 11. Rust backend (optional)

Build a backend on [rsfbclient](https://github.com/fernandobatels/rsfbclient),
the Rust Firebird client, which can talk to the server either through
`fbclient` or through its own pure-Rust wire protocol:

- [x] Prototype attach, transactions, statements and BLOBs as a Rust library
      with a C ABI, called from Perl through XS or
      [FFI::Platypus](https://metacpan.org/pod/FFI::Platypus)
      (`FFI::Platypus::Lang::Rust`): in `rust/` (not installed), on the
      pure-Rust client and FFI::Platypus; the results are in `rust/README.md`
- [x] In pure-Rust mode the backend needs no Firebird client library at
      all; prebuilt libraries for Linux and macOS come with each release, so
      that users need no Rust toolchain (`perl Makefile.PL --rust-lib=FILE`)
- [x] Ship it as an optional backend, `DBD::FirebirdRust` /
      `dbi:FirebirdRust:`, sharing the Perl side with DBD::FirebirdCpp: built
      when cargo can fetch the crates, with rsfbclient's wire client in
      `rust/vendor` (and its changes, which could go upstream)
- [x] The rest of the other drivers' features in it: scrollable cursors,
      `fb_cancel`, the batches of `execute_array`, events, the services API,
      streaming BLOBs, arrays, the schemas of the columns
- [x] Run the existing test suite against the Rust backend in CI

## 12. Project and documentation

- [x] GitHub Actions CI: Firebird 3, 4, 5, 6 × several Perl versions, 1.40
- [x] Releases to CPAN from version tags, 1.40
- [x] README rewritten (requirements, installation, quick start), 1.42
- [x] Windows (Strawberry Perl) and macOS jobs in CI, 1.66
- [x] POD: split the long `DBD::Firebird` page (DBI basics duplicated from
      the DBI docs) into a short reference and a `DBD::Firebird::Cookbook`,
      1.67
- [x] Bug tracker: GitHub issues in the POD and in the CPAN metadata
      (MetaCPAN linked to rt.cpan.org), 1.42
