#!/usr/bin/perl
#
#   fb_dbi_metadata: TYPE, PRECISION and SCALE statement attributes as DBI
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

my $orig_ver = $dbh->func( version => 'fb_database_info' )->{version};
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
    # declared precision below the storage type's maximum (RDB$FIELDS)
    [ N52 => 'NUMERIC(5,2)',          SQL_NUMERIC,       5,  2 ],
    [ D31 => 'DECIMAL(3,1)',          SQL_DECIMAL,       3,  1 ],
    [ N12 => 'NUMERIC(12,3)',         SQL_NUMERIC,       12, 3 ],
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
      [ N20  => 'NUMERIC(20,2)',            SQL_NUMERIC, 20, 2 ],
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

ok( !$dbh->{fb_dbi_metadata}, 'fb_dbi_metadata is off by default' );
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

# ------- fb_dbi_metadata ---------------------------------------------------- #

$dbh->{fb_dbi_metadata} = 1;
ok( $dbh->{fb_dbi_metadata}, 'fb_dbi_metadata switched on' );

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
    # an expression has no declared precision: storage maximum
    is( $sth->{PRECISION}[0], 9, 'expression NUMERIC(5,1): PRECISION 9 (storage maximum)' );
}

# ------- declared precision: aliases, views, domains, procedures ------------ #

my $view   = "V_$table";
my $proc   = "P_$table";
my $domain = "DM_$table";
ok( $dbh->do("CREATE DOMAIN $domain AS NUMERIC(6,2)"), 'CREATE DOMAIN' );
ok( $dbh->do("ALTER TABLE $table ADD DM $domain"), 'column of the domain' );
ok( $dbh->do("CREATE VIEW $view (VN, VE) AS SELECT N52, N52 * 2 FROM $table"), 'CREATE VIEW' );
ok( $dbh->do(<<"SQL"), 'CREATE PROCEDURE' );
CREATE PROCEDURE $proc RETURNS (PN NUMERIC(7,3)) AS
BEGIN
  PN = 1.5;
  SUSPEND;
END
SQL

{
    my $sth = $dbh->prepare("SELECT N52 AS X, T.D31, DM FROM $table T");
    is_deeply( $sth->{PRECISION}, [ 5, 3, 6 ], 'alias, table alias and domain column' );

    $sth = $dbh->prepare("SELECT VN FROM $view");
    is( $sth->{PRECISION}[0], 5, 'view column' );

    $sth = $dbh->prepare("SELECT PN FROM $proc");
    is( $sth->{PRECISION}[0], 7, 'selectable procedure output' );
    is( $sth->{SCALE}[0],     3, '... SCALE' );
}

# the lookup must not disturb an open cursor (AutoCommit on)
{
    ok( $dbh->{AutoCommit}, 'AutoCommit is on' );
    $dbh->do("INSERT INTO $table (N52) VALUES ($_)") for 1 .. 3;
    my $sth = $dbh->prepare("SELECT N52 FROM $table ORDER BY N52");
    $sth->execute;
    my @rows = $sth->fetchrow_array;
    is( $sth->{PRECISION}[0], 5, 'PRECISION read while a cursor is open' );
    while ( my @r = $sth->fetchrow_array ) { push @rows, @r }
    is( scalar @rows, 3, '... the cursor still returns all rows' );
    ok( !$sth->err, '... without error' );
}

# inside the connection's open transaction (AutoCommit off): the lookup
# uses that transaction and neither commits nor rolls it back
{
    $dbh->{AutoCommit} = 0;
    $dbh->do("INSERT INTO $table (N52) VALUES (99)");
    my $sth = $dbh->prepare("SELECT D31 FROM $table");
    is( $sth->{PRECISION}[0], 3, 'PRECISION inside an open transaction' );
    undef $sth;
    $dbh->rollback;
    $dbh->{AutoCommit} = 1;
    my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM $table WHERE N52 = 99");
    is( $n, 0, '... and the transaction was not committed' );
}

ok( $dbh->do("DROP PROCEDURE $proc"), 'DROP PROCEDURE' );
ok( $dbh->do("DROP VIEW $view"),      'DROP VIEW' );
ok( $dbh->do("ALTER TABLE $table DROP DM"), 'drop domain column' );
ok( $dbh->do("DROP DOMAIN $domain"),  'DROP DOMAIN' );

# connect attribute
{
    my ( $dbh2, $err ) = $T->connect_to_database( { fb_dbi_metadata => 1 } );
    ok( $dbh2 && $dbh2->{fb_dbi_metadata}, 'fb_dbi_metadata as a connect attribute' );
    my $sth = $dbh2->prepare("SELECT N9 FROM $table");
    is( $sth->{SCALE}[0], 3, '... gives DBI-style SCALE' );
    $dbh2->disconnect;
}

$dbh->{fb_dbi_metadata} = 0;
ok( $dbh->do("DROP TABLE $table"), "DROP TABLE $table" );
ok( $dbh->disconnect, 'disconnect' );

done_testing;
