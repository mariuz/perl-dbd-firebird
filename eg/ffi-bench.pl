#!/usr/bin/perl
#
#   Compare DBD::Firebird (XS) with DBD::FirebirdFFI on the same database.
#
#   usage: perl eg/ffi-bench.pl 'dbi:Firebird:db=...;host=...' user password [rows]
#

use strict;
use warnings;

use DBI;
use Time::HiRes qw(time);

my ( $dsn, $user, $pass, $rows ) = @ARGV;
die "usage: $0 dsn user password [rows]\n" unless $dsn;
$rows ||= 20_000;
( my $ffi_dsn = $dsn ) =~ s/^dbi:Firebird:/dbi:FirebirdFFI:/i;

my $table = 'FFI_BENCH';

my @tests = (
    [ "INSERT $rows rows (prepared, one transaction)" => sub {
            my ($dbh) = @_;
            $dbh->{AutoCommit} = 0;
            my $sth = $dbh->prepare("INSERT INTO $table VALUES (?, ?, ?, ?, ?)");
            $sth->execute( $_, "name $_", $_ * 1.5, '2026-12-17', $_ % 2 ) for 1 .. $rows;
            $dbh->commit;
            $dbh->{AutoCommit} = 1;
        }
    ],
    [ "SELECT $rows rows x 5, 5 columns" => sub {
            my ($dbh) = @_;
            my $sth = $dbh->prepare("SELECT * FROM $table");
            for ( 1 .. 5 ) {
                $sth->execute;
                1 while $sth->fetchrow_arrayref;
            }
        }
    ],
    [ '2000 x selectrow_array with a parameter' => sub {
            my ($dbh) = @_;
            my $sth = $dbh->prepare("SELECT name FROM $table WHERE id = ?");
            $dbh->selectrow_array( $sth, undef, $_ ) for 1 .. 2000;
        }
    ],
    [ '500 x prepare, execute, fetch' => sub {
            my ($dbh) = @_;
            $dbh->selectrow_array("SELECT name FROM $table WHERE id = $_") for 1 .. 500;
        }
    ],
);

my %t;
for my $driver ( [ XS => $dsn ], [ FFI => $ffi_dsn ] ) {
    my ( $name, $d ) = @$driver;
    my $dbh = DBI->connect( $d, $user, $pass, { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );
    eval { $dbh->do("DROP TABLE $table") };
    $dbh->do( "CREATE TABLE $table (id INTEGER NOT NULL PRIMARY KEY, name VARCHAR(30), "
            . 'amount DOUBLE PRECISION, d DATE, flag SMALLINT)' );
    for my $test (@tests) {
        my $start = time;
        $test->[1]->($dbh);
        $t{ $test->[0] }{$name} = time - $start;
    }
    $dbh->do("DROP TABLE $table");
    $dbh->disconnect;
}

printf "%-48s %9s %9s %7s\n", '', 'XS', 'FFI', 'FFI/XS';
for my $test (@tests) {
    my $r = $t{ $test->[0] };
    printf "%-48s %8.3fs %8.3fs %6.1fx\n", $test->[0], $r->{XS}, $r->{FFI},
        $r->{FFI} / ( $r->{XS} || 1e-9 );
}
