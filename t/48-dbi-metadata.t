#!/usr/bin/perl
#
#   ib_dbi_metadata: TYPE, PRECISION and SCALE statement attributes as DBI
#   defines them (digits, non-negative scale, standard type codes).
#

use strict;
use warnings;

use Test::More;
use DBI qw(:sql_types);

use lib 't', '.';

use TestFirebird;
my $T = TestFirebird->new;

my ( $dbh, $error_str ) = $T->connect_to_database;

if ($error_str) {
    BAIL_OUT("Unknown: $error_str!");
}

unless ( $dbh->isa('DBI::db') ) {
    plan skip_all => 'Connection to database failed, cannot continue testing';
}

my $orig_ver = $dbh->func( version => 'ib_database_info' )->{version};
( my $ver = $orig_ver ) =~ s/.*\bFirebird\s*//;
my ($major) = $ver =~ /^(\d+)\./;
$major ||= 0;

my $table = find_new_table($dbh);

# column => [ definition, TYPE, PRECISION, SCALE ]   (undef: not applicable)
my @cols = (
    [ SI  => 'SMALLINT',              SQL_SMALLINT,      5,  0 ],
    [ I   => 'INTEGER',               SQL_INTEGER,       10, 0 ],
    [ BI  => 'BIGINT',                SQL_BIGINT,        19, 0 ],
    [ N4  => 'NUMERIC(4,2)',          SQL_NUMERIC,       4,  2 ],
    [ N9  => 'NUMERIC(9,3)',          SQL_NUMERIC,       9,  3 ],
    [ N18 => 'NUMERIC(18,4)',         SQL_NUMERIC,       18, 4 ],
    [ D18 => 'DECIMAL(18,2)',         SQL_DECIMAL,       18, 2 ],
    [ F   => 'FLOAT',                 SQL_FLOAT,         7,  undef ],
    [ DP  => 'DOUBLE PRECISION',      SQL_DOUBLE,        15, undef ],
    [ C   => 'CHAR(10)',              SQL_CHAR,          'octets', undef ],
    [ V   => 'VARCHAR(20)',           SQL_VARCHAR,       'octets', undef ],
    [ BT  => 'BLOB SUB_TYPE TEXT',    SQL_LONGVARCHAR,   2147483647, undef ],
    [ BB  => 'BLOB SUB_TYPE BINARY',  SQL_LONGVARBINARY, 2147483647, undef ],
    [ DT  => 'DATE',                  SQL_TYPE_DATE,     10, undef ],
    [ TM  => 'TIME',                  SQL_TYPE_TIME,     13, 4 ],
    [ TS  => 'TIMESTAMP',             SQL_TYPE_TIMESTAMP, 24, 4 ],
    [ BO  => 'BOOLEAN',               SQL_BOOLEAN,       1,  undef ],
);

if ( $major >= 4 ) {
    push @cols,
      [ I128 => 'INT128',                   SQL_DECIMAL, 39, 0 ],
      [ N38  => 'NUMERIC(38,6)',            SQL_NUMERIC, 38, 6 ],
      [ D38  => 'DECIMAL(38,0)',            SQL_DECIMAL, 38, 0 ],
      [ DF16 => 'DECFLOAT(16)',             SQL_DECIMAL, 16, undef ],
      [ DF34 => 'DECFLOAT(34)',             SQL_DECIMAL, 34, undef ],
      [ TMZ  => 'TIME WITH TIME ZONE',      SQL_TYPE_TIME_WITH_TIMEZONE,      21, 4 ],
      [ TSZ  => 'TIMESTAMP WITH TIME ZONE', SQL_TYPE_TIMESTAMP_WITH_TIMEZONE, 32, 4 ];
}

my $ddl = "CREATE TABLE $table (\n  "
  . join( ",\n  ", map { "$_->[0] $_->[1]" } @cols ) . "\n)";
ok( $dbh->do($ddl), "CREATE TABLE $table" );

my $sql = "SELECT " . join( ', ', map { $_->[0] } @cols ) . " FROM $table";

# ------- default: unchanged legacy values ----------------------------------- #

ok( !$dbh->{ib_dbi_metadata}, 'ib_dbi_metadata is off by default' );
my %legacy;
{
    my $sth = $dbh->prepare($sql);
    @legacy{qw(TYPE PRECISION SCALE)} =
      map { [ @{ $sth->{$_} } ] } qw(TYPE PRECISION SCALE);
    my %idx = map { $cols[$_][0] => $_ } 0 .. $#cols;
    is( $legacy{TYPE}[ $idx{N9} ],      SQL_INTEGER, 'legacy: NUMERIC(9,3) TYPE is INTEGER' );
    is( $legacy{SCALE}[ $idx{N9} ],     -3,          'legacy: NUMERIC(9,3) SCALE is -3' );
    is( $legacy{PRECISION}[ $idx{I} ],  4,           'legacy: INTEGER PRECISION is 4 (bytes)' );
}

# ------- ib_dbi_metadata ---------------------------------------------------- #

$dbh->{ib_dbi_metadata} = 1;
ok( $dbh->{ib_dbi_metadata}, 'ib_dbi_metadata switched on' );

{
    my $sth = $dbh->prepare($sql);
    my ( $type, $prec, $scale ) = @{$sth}{qw(TYPE PRECISION SCALE)};

    for my $i ( 0 .. $#cols ) {
        my ( $name, $def, $t, $p, $s ) = @{ $cols[$i] };
        $p = $legacy{PRECISION}[$i] if $p eq 'octets';    # byte length
        is( $type->[$i],  $t, "$def: TYPE" );
        is( $prec->[$i],  $p, "$def: PRECISION" );
        is( $scale->[$i], $s, "$def: SCALE" );
    }

    $sth->execute;
    is_deeply( $sth->{SCALE}, $scale, 'same values after execute' );
    $sth->finish;
}

# expressions
{
    my $sth = $dbh->prepare(
        "SELECT CAST(1.5 AS NUMERIC(5,1)), CAST(1 AS INTEGER), 'abc' FROM RDB\$DATABASE");
    is_deeply( $sth->{TYPE}, [ SQL_NUMERIC, SQL_INTEGER, SQL_CHAR ], 'expression TYPE' );
    is_deeply( $sth->{SCALE}, [ 1, 0, undef ], 'expression SCALE' );
}

# connect attribute
{
    my ( $dbh2, $err ) = $T->connect_to_database( { ib_dbi_metadata => 1 } );
    ok( $dbh2 && $dbh2->{ib_dbi_metadata}, 'ib_dbi_metadata as a connect attribute' );
    my $sth = $dbh2->prepare("SELECT N9 FROM $table");
    is( $sth->{SCALE}[0], 3, '... gives DBI-style SCALE' );
    $dbh2->disconnect;
}

$dbh->{ib_dbi_metadata} = 0;
ok( $dbh->do("DROP TABLE $table"), "DROP TABLE $table" );
ok( $dbh->disconnect, 'disconnect' );

done_testing;
