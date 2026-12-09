#!/usr/local/bin/perl
#
#
#   This is a test for statement attributes being present appropriately.
#

# 2011-01-29 stefansbv
# New version based on t/testlib.pl and Firebird.dbtest

use strict;
use warnings;

use Test::More;
use DBI qw(:sql_types);

use lib 't','.';

use TestFirebird;
my $T = TestFirebird->new;

my ( $dbh, $error_str ) = $T->connect_to_database( { ChopBlanks => 1 } );

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

ok($dbh, 'Connected to the database');

# DBI->trace(4, "trace.txt");

# ------- TESTS ------------------------------------------------------------- #

#
#   Find a possible new table name
#
my $table = find_new_table($dbh);
ok($table, "TABLE is '$table'");

#
#   Create a new table
#

my $def =<<"DEF";
CREATE TABLE $table (
    id   INTEGER PRIMARY KEY,
    name VARCHAR(64)
)
DEF
ok($dbh->do($def), "CREATE TABLE $table");

my $sql_sele = qq{SELECT * FROM $table};

# the attributes are available right after prepare, and again after execute
for my $when (qw(prepare execute)) {
    ok( my $cursor = $dbh->prepare($sql_sele), "PREPARE SELECT ($when)" );
    if ( $when eq 'execute' ) {
        ok( $cursor->execute, 'EXECUTE SELECT' );
    }

    my ( $types, $names, $fields, $nullable, $prec, $scale ) =
      @{$cursor}{qw(TYPE NAME NUM_OF_FIELDS NULLABLE PRECISION SCALE)};

    is( $fields,     2,      "after $when: CHECK FIELDS NUMBER" );
    is( $names->[0], 'ID',   "after $when: CHECK NAME for field 1" );
    is( $names->[1], 'NAME', "after $when: CHECK NAME for field 2" );

    is( $nullable->[0], q{}, "after $when: CHECK NULLABLE for field 1" );
    is( $nullable->[1], 1,   "after $when: CHECK NULLABLE for field 2" );

    is( $types->[0], SQL_INTEGER, "after $when: CHECK TYPE for field 1" );
    is( $types->[1], SQL_VARCHAR, "after $when: CHECK TYPE for field 2" );

    is( scalar @$prec,  2, "after $when: PRECISION has 2 entries" );
    is( scalar @$scale, 2, "after $when: SCALE has 2 entries" );
    is_deeply( $cursor->{NAME_lc}, [qw(id name)], "after $when: NAME_lc" );

    ok( $cursor->finish, "FINISH ($when)" );
}

# statements without a result set
{
    my $ins = $dbh->prepare("INSERT INTO $table (id, name) VALUES (?, ?)");
    is( $ins->{NUM_OF_FIELDS}, 0, 'INSERT: NUM_OF_FIELDS is 0 after prepare' );
    is( $ins->{NUM_OF_PARAMS}, 2, 'INSERT: NUM_OF_PARAMS is 2' );
    ok( $ins->execute( 1, 'one' ), 'INSERT executes' );
    is( $ins->{NUM_OF_FIELDS}, 0, 'INSERT: NUM_OF_FIELDS is 0 after execute' );

    my $ret = $dbh->prepare(
        "INSERT INTO $table (id, name) VALUES (?, ?) RETURNING id, name");
    is( $ret->{NUM_OF_FIELDS}, 2, 'INSERT .. RETURNING: 2 fields after prepare' );
    is_deeply( $ret->{NAME}, [qw(ID NAME)], 'INSERT .. RETURNING: NAME' );
    ok( $ret->execute( 2, 'two' ), 'INSERT .. RETURNING executes' );
    is_deeply( [ $ret->fetchrow_array ], [ 2, 'two' ], 'INSERT .. RETURNING values' );
}

# a statement handle prepared but never executed is fine to destroy
{
    my $sth = $dbh->prepare($sql_sele);
    is( $sth->{NUM_OF_FIELDS}, 2, 'prepared only' );
    undef $sth;
    pass('destroyed without execute');
}

#
#  Drop the test table
#
ok($dbh->do("DROP TABLE $table"), "DROP TABLE '$table'");

#
#   Finally disconnect.
#
ok($dbh->disconnect, 'DISCONNECT');

done_testing;
