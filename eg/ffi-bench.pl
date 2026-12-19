#!/usr/bin/perl
#
#   Compare DBD::Firebird (XS) with DBD::FirebirdFFI and, for a server of
#   Firebird 3.0 or later, DBD::FirebirdPP on the same database.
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
my @names = qw(XS FFI PP);
my %driver = ( XS => 'Firebird', FFI => 'FirebirdFFI', PP => 'FirebirdPP' );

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
for my $name (@names) {
    ( my $d = $dsn ) =~ s/^dbi:Firebird:/dbi:$driver{$name}:/i;
    my $dbh = eval {
        DBI->connect( $d, $user, $pass, { RaiseError => 1, PrintError => 0, AutoCommit => 1 } );
    } or warn("$name: $@"), next;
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

@names = grep { $t{ $tests[0][0] }{$_} } @names;
printf "%-44s" . ' %9s' x @names . "\n", '', @names;
for my $test (@tests) {
    printf "%-44s" . ' %8.3fs' x @names . "\n", $test->[0], @{ $t{ $test->[0] } }{@names};
}
