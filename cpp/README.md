# DBD::FirebirdCpp: a prototype on fb-cpp

The first item of section 10 of the [road map](../ROADMAP.md): attachments,
transactions, statements and BLOBs through
[fb-cpp](https://github.com/asfernandes/fb-cpp), a C++20 wrapper of the OO API
of Firebird. It is measured here against the XS driver (the ISC API) for speed
and code size.

It is a prototype: it is not built or installed with DBD::Firebird (the main
`Makefile.PL` does not go into this directory, and `MANIFEST.SKIP` leaves it
out of the distribution).

## Building

fb-cpp is built without CMake, vcpkg or Boost, into a static library:

    git clone https://github.com/asfernandes/fb-cpp
    sh build-fb-cpp.sh fb-cpp $FIREBIRD_HOME/include
    perl Makefile.PL FBCPP_DIR=fb-cpp FIREBIRD_HOME=$FIREBIRD_HOME
    make
    FIREBIRD_DATABASE=localhost:/path/test.fdb make test

The compiler must know C++20 (GCC 12 or Clang 15 and later). fb-cpp needs the
headers of Firebird 4.0 or later, but runs on the client library of 3.0 as
well: for a 3.0 client add `FIREBIRD_INCLUDE=/path/to/firebird-5/include`.

## What it does

- `cpp/FirebirdCpp.xs` (C++): the attachment, the transaction and the statement
  as Perl objects, the values of a row converted in C++. Errors of Firebird
  give the same `err` (the SQLCODE) and `errstr` as the XS driver, and the
  SQLSTATE of `fb_sqlstate`, as DBD::FirebirdFFI.
- `cpp/lib/DBD/FirebirdCpp.pm`: the DBI driver, in Perl: the DSN and connection
  attributes of DBD::Firebird, AutoCommit, commit and rollback, `prepare`,
  `execute` with parameters, `fetch`, `rows`, ChopBlanks, `ib_enable_utf8`, the
  BLOBs (read whole, and written from a parameter).
- `t/01-basic.t`: 38 tests. They pass on Firebird 3.0, 4.0, 5.0 and 6.0
  (snapshot), with the client library of the same version.

Not there: the catalog methods, the info and `fb_*` methods, events, services,
arrays, scrollable cursors, batches, the date formats (dates are ISO 8601).

## Speed

The same work through the three drivers, on Firebird 5.0 over TCP on one
machine: Perl 5.40, the drivers taking turns in each round, the best of 5
rounds, in seconds:

|                       | XS    | fb-cpp | FFI   |
|-----------------------|-------|--------|-------|
| 50 connects           | 0.340 | 0.342  | 0.336 |
| 20000 inserts (5 columns, prepared) | 2.532 | 2.912 | 5.119 |
| fetch 20000 rows (5 columns)        | 0.167 | 0.117 | 0.587 |
| 1000 prepare + execute              | 0.423 | 0.521 | 0.814 |
| 100 BLOBs of 100 kB, written and read | 0.240 | 0.148 | 0.162 |

- Fetching is faster than XS by about a third: the values are converted in
  C++ from the message buffer, without the SQLDA. (XS also formats the dates
  through `strftime`, for `ib_timestampformat`.)
- BLOBs are faster by a third to a half: fb-cpp reads and writes them in
  segments of 64 kB; XS asks for the BLOB's length first, then reads it.
- An insert is slower by 15 %: about 30 µs a row is the Perl side, because
  DBI calls a driver written in Perl through its dispatcher; the C++ calls
  alone take 139 µs a row, XS takes 121 µs with DBI. An `execute` in XS, as
  DBI's `Driver.xst` gives it, would remove most of the difference.
- The packets on the wire are the same for the three drivers: 4 per insert
  (the execute and the row count), 18 for 2000 fetched rows.

## Code size

|                                   | XS (ISC API) | fb-cpp prototype |
|-----------------------------------|--------------|------------------|
| C or C++ of the driver            | 7676 lines (`dbdimp.c`, `dbdimp.h`, `Firebird.xs`) | 722 lines (`FirebirdCpp.xs`) |
| Perl of the driver                | 1218 lines (`Firebird.pm`) | 292 lines |
| parameters and rows to and from text | 644 lines (`ib_fill_isqlda`, `dbd_st_fetch`) | 195 lines |
| library to build                  | none          | fb-cpp: 10033 lines, built in 8 s |
| shared object (stripped)          | 204 kB        | 502 kB (fb-cpp linked in, and libstdc++) |

The XS driver does much more, so only the last three rows compare like with
like. The row of conversions is where fb-cpp saves code: its parameter setters
parse text into every type (`setString`), and the types of Firebird 4.0
(INT128, DECFLOAT, time zones) come as text through it without code of the
driver's.

## What it shows

- fb-cpp builds without its CMake and vcpkg setup: 14 files of C++20, no
  Boost, in seconds; a `Makefile.PL` can do it.
- The speed is that of XS or better, except where the driver is in Perl: the
  backend should keep the statement methods in C++ (DBI's `Driver.xst`), as
  DBD::Firebird does, and share the Perl side (attributes, catalog, info)
  with the other drivers through DBD::Firebird::Driver.
- What MakeMaker defines on the command line (`VERSION`, `XS_VERSION`) must
  be hidden from fb-cpp's headers, and `class` cannot name an XS parameter.
- fb-cpp's `Statement::execute` always passes the output metadata; for a
  statement without columns the prototype calls `IStatement::execute` itself,
  with none.
- The SQLSTATE: fb-cpp reads only the one the server sends;
  `fb_sqlstate` of the client gives it for every error, as the ISC API does.
