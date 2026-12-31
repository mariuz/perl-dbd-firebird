# DBD::FirebirdCpp: a driver on fb-cpp

Section 10 of the [road map](../ROADMAP.md): a backend of DBD::Firebird on
[fb-cpp](https://github.com/asfernandes/fb-cpp), a C++20 wrapper of the OO
API of Firebird, by Adriano dos Santos Fernandes. fb-cpp comes with the
distribution, in `fb-cpp/` (see `fb-cpp/VENDORED.md`, MIT license).

## Building

The main `Makefile.PL` builds this driver too, when it finds

- a compiler of C++20: `$CXX`, or the C++ compiler of Perl's C compiler (`gcc`
  gives `g++`, `clang` gives `clang++`): GCC 12 or later, Clang 15 or later
  with the libstdc++ of GCC 12 or later, or Clang with libc++ 20 or later
  (older ones have no `std::from_chars` for floating point). GCC 12 has no
  `<format>`: `compat/format` has what fb-cpp uses of it;
- the headers of Firebird 4.0 or later (`FIREBIRD_INCLUDE`, or those of
  `FIREBIRD_HOME`);
- Linux, a BSD or macOS (not Windows yet).

It tries to compile one file of fb-cpp first, and says which it does:

    Will build DBD::FirebirdCpp too (with g++).
    DBD::FirebirdCpp will not be built: g++ does not compile fb-cpp (C++20): [the compiler's first error].

`perl Makefile.PL --no-cpp` (or `DBD_FIREBIRD_NO_CPP=1`) leaves it out.
fb-cpp is compiled without CMake, vcpkg or Boost, from its 11 source files
(not those of the services API), into the driver's shared object. The
driver runs on the client library of Firebird 3.0 and later; with the
headers of 4.0 or later, a client of 3.0 has what fb-cpp asks of it.

## Testing

    DBD_FIREBIRD_TEST_CPP=1 make test

runs the tests of DBD::Firebird through `dbi:FirebirdCpp:`; each test skips
what the driver does not have yet (see `%MISSING` in `t/TestFirebird.pm`).
`t/cpp-basic.t` and `t/cpp-oo.t` are its own tests, which run in every
`make test` when it is built. The whole suite passes on Firebird 4.0, 5.0
and 6.0 (snapshot); CI runs it in each job but those of Firebird 3.0.

## How it is made

- `FirebirdCpp.xs` (C++): the attachment, the transaction and the statement
  as Perl objects. The parameters go in a message of the driver's own, as
  text (VARCHAR) that the server converts, so they take what the other
  drivers take; BLOBs and BOOLEANs are written as they are. A row is read
  from fb-cpp's message buffer and converted in C++: numbers, text, BLOBs
  (up to `LongReadLen`), the dates as days and ticks for the Perl side to
  format, and the types of Firebird 4.0 (INT128, DECFLOAT, NUMERIC up to 38
  digits) as fb-cpp gives them, as text.
- `execute_array` uses the batches of Firebird 4.0 (`IBatch`), in chunks of
  8 MB, under a savepoint; rows with an error, and those the server gave no
  message for, run alone, as in the other drivers.
- `lib/DBD/FirebirdCpp.pm`: the DBI driver, in Perl. The DSN, the connection
  attributes, transactions, the statement attributes, the catalog, the info
  and the `fb_*` methods are those that DBD::FirebirdFFI and DBD::FirebirdPP
  share (`DBD::Firebird::Driver` and `DBD::Firebird::Common`): it gives the
  same values and errors, with the date formats of DBD::Firebird.

Not there yet: events, the services API, ARRAY columns, BLOBs read or
written piece by piece (`fb_blob_stream`, `fb_blob_create`), the schemas of
the columns (Firebird 6.0), and the embedded engine.

## Speed

The same work through three drivers, on Firebird 5.0 over TCP on one
machine (Perl 5.40). The drivers take turns in each round, and the table
shows the best of 5 rounds, in seconds:

|                                       | XS    | Cpp   | FFI   |
|---------------------------------------|-------|-------|-------|
| 50 connects                           | 0.382 | 0.381 | 0.370 |
| 20000 inserts (5 columns, prepared)   | 3.286 | 4.119 | 6.454 |
| fetch 20000 rows (5 columns)          | 0.157 | 0.406 | 0.584 |
| 1000 prepare + execute                | 0.676 | 1.025 | 0.987 |
| 100 BLOBs of 100 kB, written and read | 0.324 | 0.229 | 0.227 |

- BLOBs are faster than XS by about a third. fb-cpp reads and writes them
  in segments of 64 kB, while XS asks for the BLOB's length before reading
  it.
- The rest is slower than XS, because DBI calls a driver written in Perl
  through its dispatcher, and the Perl side does the work of the other
  drivers.
  - An insert takes about 40 µs more a row than in XS.
  - A fetched TIMESTAMP is formatted in Perl (`ib_timestampformat`), as in
    DBD::FirebirdFFI and DBD::FirebirdPP. A row without dates goes from C++
    to DBI as it is.
- The prototype read rows faster than XS (0.117 s), but it gave ISO dates
  only, and none of the shared attributes. Keeping the statement methods in
  C++, with DBI's `Driver.xst` as DBD::Firebird does, would bring that
  speed back.

## Code size

|                                   | XS (ISC API) | DBD::FirebirdCpp |
|-----------------------------------|--------------|------------------|
| C or C++ of the driver            | 9992 lines (`dbdimp.c`, `dbdimp.h`, `Firebird.xs`) | 1234 lines (`FirebirdCpp.xs`) |
| Perl of the driver                | 1717 lines (`Firebird.pm`) | 1067 lines, with the POD (and the 2018 lines shared with the other drivers) |
| library                           | none          | fb-cpp: 2662 lines of C++ compiled, 12233 of headers |
| shared object (stripped)          | 204 kB        | 414 kB (fb-cpp linked in) |

## What it shows

- fb-cpp builds without its CMake and vcpkg setup, from a `Makefile.PL`:
  what MakeMaker defines on the command line (`VERSION`, `XS_VERSION`) must
  be kept from fb-cpp's sources, and `class` cannot name an XS parameter.
- fb-cpp's own parameter setters parse text themselves and refuse some of
  what Firebird takes (`' 4'`, `'17:14'`); a message of text parameters that
  the server converts gives the behaviour of the other drivers, with less
  code.
- fb-cpp's `Statement::execute` always passes the output metadata, and its
  `fetchAbsolute` takes an unsigned position (not one from the end): the
  driver calls the OO API for those, through `getStatementHandle`.
- fb-cpp's `BatchCompletionState::getStatus` copies the status vector of an
  `IStatus` that it then disposes of: the strings of the error are freed
  memory. The driver reads `IBatchCompletionState` itself.
- The server keeps the messages of the first errors of a batch only
  (`DETAILED_ERRORS`, 256 at most): the rows after those run alone.
- A server before 6.0 checks the length of a text parameter it need not
  convert in the first row of a batch only: VARCHAR parameters are declared
  one byte longer, so the server checks each value.
- The objects of a connection belong to the process that made it: a forked
  child leaves them alone when it ends, not to end the parent's connection.
