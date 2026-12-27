# DBD::Firebird

[![CI](https://github.com/mariuz/perl-dbd-firebird/actions/workflows/ci.yml/badge.svg)](https://github.com/mariuz/perl-dbd-firebird/actions/workflows/ci.yml)
[![CPAN version](https://badge.fury.io/pl/DBD-Firebird.svg)](https://metacpan.org/dist/DBD-Firebird)

[DBI](https://metacpan.org/pod/DBI) driver for the
[Firebird](https://firebirdsql.org/) relational database.

```perl
use DBI;

my $dbh = DBI->connect(
    'dbi:Firebird:db=/srv/db/employee.fdb;host=localhost;fb_charset=UTF8',
    'SYSDBA', 'masterkey',
    { RaiseError => 1, AutoCommit => 1, fb_enable_utf8 => 1 },
);

my $sth = $dbh->prepare('SELECT emp_no, first_name FROM employee WHERE dept_no = ?');
$sth->execute(600);
while (my $row = $sth->fetchrow_hashref) {
    print "$row->{EMP_NO} $row->{FIRST_NAME}\n";
}
```

## Features

- Firebird **3, 4, 5 and 6** (tested in CI); older servers back to 2.5 are
  expected to work but are no longer tested
- All Firebird data types, including `BOOLEAN`, `INT128`,
  `NUMERIC/DECIMAL(38)`, `DECFLOAT`, `TIMESTAMP/TIME WITH TIME ZONE`, BLOBs
  and arrays
- Transactions with full control of isolation level, lock resolution and
  table reservation (`fb_set_tx_param`), soft commits
- Database events (`POST_EVENT`): blocking waits and callbacks
- Database and transaction information (`fb_database_info`, `fb_tx_info`),
  query plans (`fb_plan`)
- Creating and dropping databases, `gfix`-style settings
- `DBD::FirebirdEmbedded` for the embedded engine (no server needed)

See the [roadmap](ROADMAP.md) for what is planned next. The reference is
`perldoc DBD::Firebird` ([MetaCPAN](https://metacpan.org/pod/DBD::Firebird)),
examples and common questions are in `perldoc DBD::Firebird::Cookbook`
([MetaCPAN](https://metacpan.org/pod/DBD::Firebird::Cookbook)).

`DBD::FirebirdFFI` (`dbi:FirebirdFFI:`) is a prototype of a second backend
with most of the features of the first: it calls the client library through
[FFI::Platypus](https://metacpan.org/pod/FFI::Platypus), so it needs no C
compiler and no Firebird headers; see `perldoc DBD::FirebirdFFI`.

`DBD::FirebirdPP` (`dbi:FirebirdPP:`) is a first prototype of a driver in Perl
only: it speaks the Firebird wire protocol itself and does not need the client
library either. It has events and the services API too; `perldoc
DBD::FirebirdPP` says what is still missing.

`DBD::FirebirdCpp` (`dbi:FirebirdCpp:`) is a driver on
[fb-cpp](https://github.com/asfernandes/fb-cpp), the C++ wrapper of the OO
API of Firebird, which comes with the distribution. It is built too when a
C++20 compiler and the headers of Firebird 4.0 or later are found (Linux, the
BSDs, macOS); `perl Makefile.PL --no-cpp` leaves it out. Events, the
services API, arrays and streaming BLOBs are still missing; see
`perldoc DBD::FirebirdCpp` and [cpp/README.md](cpp/README.md).

`DBD::FirebirdRust` (`dbi:FirebirdRust:`) is a driver on
[rsfbclient](https://github.com/fernandobatels/rsfbclient), the Firebird
client written in Rust, in its own implementation of the wire protocol: it
needs no Firebird client library. It is built too when `cargo` can fetch the
crates it needs and FFI::Platypus is installed (Linux, the BSDs, macOS);
`perl Makefile.PL --no-rust` leaves it out. Without a Rust toolchain, use the
library built for the release: see
[Prebuilt library](rust/README.md#prebuilt-library). It has what DBD::FirebirdCpp
has, events, the services API, arrays and streaming BLOBs; see
`perldoc DBD::FirebirdRust` and
[rust/README.md](rust/README.md).

## Installation

From CPAN:

```sh
cpanm DBD::Firebird
```

DBD::Firebird is an XS module. Building it needs:

- Perl 5.8.1 or newer (threaded Perl on FreeBSD) and DBI 1.41 or newer
- A C compiler
- The Firebird client library (`libfbclient`) and its headers (`ibase.h`)

Without a compiler or the headers, install only
`DBD::FirebirdFFI` (DSN `dbi:FirebirdFFI:`). It needs the client
library, Perl 5.10 or newer and FFI::Platypus:

```sh
cpanm --configure-args=--ffi DBD::Firebird
# or in a source checkout
perl Makefile.PL --ffi
```

Without the client library as well, install only the prototype
`DBD::FirebirdPP` (DSN `dbi:FirebirdPP:`). It needs Perl 5.10 or newer with
64-bit integers, on Windows also Crypt::URandom, and a server of Firebird 3.0
or later:

```sh
cpanm --configure-args=--pp DBD::Firebird
# or in a source checkout
perl Makefile.PL --pp
```

### Linux

| Distribution | Packages |
| --- | --- |
| Debian, Ubuntu | `sudo apt-get install firebird-dev libdbi-perl` |
| Fedora, RHEL and derivatives | `sudo dnf install firebird-devel perl-DBI` |
| openSUSE | `sudo zypper install firebird-devel perl-DBI` |

The Debian and Ubuntu packages also provide the `libdbd-firebird-perl`
package if you do not need the latest version.

The Firebird engine loads the ICU library at run time, and some
distributions do not list it as a package dependency. When the engine runs
inside the Perl process (`DBD::FirebirdEmbedded`, or `make test` without a
Firebird server) and fails with "Could not find acceptable ICU library",
install ICU: `sudo dnf install libicu` on Fedora, `libicu-dev` or the
`libicuNN` runtime package on Debian and Ubuntu. A client that only talks to
a Firebird server does not need it.

### macOS

Install Firebird with the official installer. `Makefile.PL` finds
`/Library/Frameworks/Firebird.framework` on its own.

The client library of the Firebird 5 package loads its plugins (such as
`libChaCha` for wire encryption) through an rpath it does not set, so a
connection can fail with "Error loading plugin ChaCha64 ... no LC_RPATH's
found". The script
[`macos-fbclient-paths.sh`](.github/scripts/macos-fbclient-paths.sh), which
the CI uses, replaces these references with absolute paths. It also links
Homebrew's zlib under the wrong name the server looks for
(`libz.dylib.1.dylib`), so that zip backups work.

Other limits of this package: the client library finds no zlib, so there
is no wire compression, and the engine finds no ICU library, so
`DBD::FirebirdEmbedded` does not work with it.

### Windows

Use [Strawberry Perl](https://strawberryperl.com/), which includes a
compiler, and install Firebird (the client components are enough). Then run
`cpanm DBD::Firebird`, or `perl Makefile.PL` and `gmake` in a source checkout.

### Firebird installed in a custom location

`Makefile.PL` looks for Firebird in the usual places and with `fb_config`.
Otherwise point it to the installation:

```sh
FIREBIRD_HOME=/opt/firebird perl Makefile.PL
# or separately
FIREBIRD_INCLUDE=/opt/firebird/include FIREBIRD_LIB=/opt/firebird/lib perl Makefile.PL
```

### From a source checkout

```sh
perl Makefile.PL
make
make test      # see "Running the tests"
make install
```

## Running the tests

The tests need a running Firebird server and a user allowed to create a
database. Without a password in the environment they are skipped.

| Variable | Meaning | Default |
| --- | --- | --- |
| `DBI_PASS` or `ISC_PASSWORD` | password (required) | |
| `DBI_USER` or `ISC_USER` | user name | `SYSDBA` |
| `FIREBIRD_DATABASE` | path of the test database (on the server at `localhost`) | `dbd-fb-testdb.fdb` in the temporary directory |

```sh
ISC_PASSWORD=masterkey make test
```

The easiest way to get a server is the official Docker image. Mount a
directory at the same path inside the container, so that the database path is
the same for the tests and for the server:

```sh
mkdir -p /tmp/fbtest && chmod 777 /tmp/fbtest
docker run -d --name firebird -p 3050:3050 \
    -e FIREBIRD_ROOT_PASSWORD=masterkey \
    -v /tmp/fbtest:/tmp/fbtest firebirdsql/firebird:5
FIREBIRD_DATABASE=/tmp/fbtest/test.fdb ISC_PASSWORD=masterkey make test
```

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) shows the complete
setup used in CI, including the matching client library for each Firebird
version.

## Releasing

1. Update `$VERSION` in `Firebird.pm` and add an entry for it at the top of
   `Changes`.
2. Commit, then tag and push the version: `git tag 1.42 && git push origin 1.42`.

The [release workflow](.github/workflows/release.yml) checks the tag against
`$VERSION` and `Changes`, builds the distribution, creates the GitHub
release and uploads it to PAUSE (with the `PAUSE_USERNAME` and
`PAUSE_PASSWORD` repository secrets).

## Support

- Bugs and feature requests: <https://github.com/mariuz/perl-dbd-firebird/issues>
- Firebird documentation: <https://firebirdsql.org/en/documentation/>

## Copyright and license

- Copyright © 2015  Stefan Roas
- Copyright © 2014  H.Merijn Brand - Tux
- Copyright © 2010-2026  Popa Adrian Marius
- Copyright © 2011-2013  Stefan Suciu
- Copyright © 2011-2015, 2017, 2024, 2025  Damyan Ivanov
- Copyright © 2011  Alexandr Ciornii
- Copyright © 2010-2014  Mike Pomraning
- Copyright © 1999-2005  Edwin Pratomo
- Portions Copyright © 2001-2005  Daniel Ritz

You may distribute under the terms of either the GNU General Public
License or the Artistic License, as specified in the Perl README file
(<https://dev.perl.org/licenses/artistic.html>).
